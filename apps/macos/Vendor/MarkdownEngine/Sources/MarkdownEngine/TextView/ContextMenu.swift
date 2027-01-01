//
//  ContextMenu.swift
//  MarkdownEngine
//
//  Created by Luca Chen on 20.06.25.
//
//  Right-click menu with toggleable Markdown formatting actions.
//
//  Two rules here, both learned from silent data loss (25.07.26):
//
//  1. Never publish the binding. `didChangeText()` already enqueues the STORAGE
//     form; a handler enqueueing `self.text = tv.string` lands second on the
//     same queue and wins — and `tv.string` is the DISPLAY form, where every
//     `|UUID` has been moved out of the text into metadata.
//  2. Never rewrite retained text. Rebuilding a span from `tv.string` and
//     writing it back destroys `.wikiLinkID` on anything inside it, which is the
//     only copy of a link's UUID once its metadata range shifts. Use
//     `replacePreservingAttributes` or edit only the characters that change.
//

import Cocoa
import SwiftUI

extension NativeTextViewWrapper.Coordinator {
    // The engine ships no built-in menu (API-only). It hands the default NSMenu + the
    // current selection to the embedder's onBuildContextMenu hook, which returns the menu
    // to show. The didMarkdown* actions below stay so embedders can drive them via the bus.
    public func textView(_ textView: NSTextView,
                         menu: NSMenu,
                         for event: NSEvent,
                         at charIndex: Int) -> NSMenu? {
        // Drop the system rich-text "Font" submenu (Bold/Italic/Show Colors…). Those apply
        // NSFont traits/colors that do nothing in a markdown editor (the engine owns styling),
        // so showing them would mislead. Identified by its font-panel action (locale-independent),
        // with a title fallback.
        if let fontIndex = menu.items.firstIndex(where: { item in
            if item.title == "Font" { return true }
            return item.submenu?.items.contains { $0.action == #selector(NSFontManager.orderFrontFontPanel(_:)) } ?? false
        }) {
            menu.removeItem(at: fontIndex)
        }
        guard let build = onBuildContextMenu else { return menu }
        return build(menu, textView.selectedRange())
    }

    /// Returns the smallest bold or boldItalic token that fully contains the selection, or nil when the selection isn't enclosed by emphasis with a bold trait.
    func enclosingBoldToken(for selection: NSRange, in text: String) -> MarkdownToken? {
        let tokens = parsedDocument(for: text).tokens
        return tokens.first { token in
            (token.kind == .bold || token.kind == .boldItalic) && tokenEncloses(token, selection: selection)
        }
    }

    /// Returns the smallest italic or boldItalic token that fully contains the selection, or nil when the selection isn't enclosed by emphasis with an italic trait.
    func enclosingItalicToken(for selection: NSRange, in text: String) -> MarkdownToken? {
        let tokens = parsedDocument(for: text).tokens
        return tokens.first { token in
            (token.kind == .italic || token.kind == .boldItalic) && tokenEncloses(token, selection: selection)
        }
    }

    func isSelectionBold(in nsText: NSString, range: NSRange) -> Bool {
        return enclosingBoldToken(for: range, in: nsText as String) != nil
    }

    func isSelectionItalic(in nsText: NSString, range: NSRange) -> Bool {
        return enclosingItalicToken(for: range, in: nsText as String) != nil
    }

    /// Returns the smallest highlight token that fully contains the selection, or nil.
    /// Highlight is extension-supplied; without a registered `HighlightExtension`
    /// no such token exists and the toggle only wraps/unwraps literal `==`.
    func enclosingHighlightToken(for selection: NSRange, in text: String) -> MarkdownToken? {
        enclosingToken(of: .extensionSpan(HighlightExtension.identifier), for: selection, in: text)
    }

    func isSelectionHighlight(in nsText: NSString, range: NSRange) -> Bool {
        return enclosingHighlightToken(for: range, in: nsText as String) != nil
    }

    /// Strikethrough is extension-supplied; without a registered
    /// `StrikethroughExtension` no such token exists and the toggle only
    /// wraps/unwraps literal `~~`.
    func isSelectionStrikethrough(in nsText: NSString, range: NSRange) -> Bool {
        return enclosingToken(of: .extensionSpan(StrikethroughExtension.identifier), for: range, in: nsText as String) != nil
    }

    func isSelectionInlineCode(in nsText: NSString, range: NSRange) -> Bool {
        return enclosingToken(of: .inlineCode, for: range, in: nsText as String) != nil
    }

    /// Returns the smallest token of `kind` that fully contains the selection, or nil.
    private func enclosingToken(of kind: MarkdownTokenKind, for selection: NSRange, in text: String) -> MarkdownToken? {
        let tokens = parsedDocument(for: text).tokens
        return tokens.first { $0.kind == kind && tokenEncloses($0, selection: selection) }
    }

    /// Expands the given text location outward to the nearest alphanumeric
    /// + underscore word boundaries. Returns nil when no word characters
    /// are adjacent to the location.
    private func wordRange(at location: Int, in nsText: NSString) -> NSRange? {
        guard location >= 0, location <= nsText.length else { return nil }
        let charSet = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "_"))
        var start = location
        while start > 0 {
            let ch = nsText.character(at: start - 1)
            guard let scalar = Unicode.Scalar(ch), charSet.contains(scalar) else { break }
            start -= 1
        }
        var end = location
        while end < nsText.length {
            let ch = nsText.character(at: end)
            guard let scalar = Unicode.Scalar(ch), charSet.contains(scalar) else { break }
            end += 1
        }
        let length = end - start
        return length > 0 ? NSRange(location: start, length: length) : nil
    }

    private func tokenEncloses(_ token: MarkdownToken, selection: NSRange) -> Bool {
        return selection.location >= token.range.location
            && NSMaxRange(selection) <= NSMaxRange(token.range)
    }

    /// Replace `range` with `newText`, carrying the attributes of `retained`
    /// onto its new home at `newOffset` within `newText`.
    ///
    /// `retained` is a subrange of the CURRENT storage whose characters survive
    /// verbatim. See the file header for why a plain replacement is unsafe.
    /// Returns false when the text view refused the edit, so callers can skip
    /// their selection update.
    @discardableResult
    private func replacePreservingAttributes(
        in range: NSRange,
        with newText: String,
        retaining retained: NSRange,
        at newOffset: Int
    ) -> Bool {
        guard let tv = textView, let storage = tv.textStorage else { return false }
        guard tv.shouldChangeText(in: range, replacementString: newText) else { return false }

        let replacement = NSMutableAttributedString(string: newText, attributes: tv.typingAttributes)
        let carried = storage.attributedSubstring(from: retained)
        let target = NSRange(location: newOffset, length: carried.length)
        // Defensive: a caller that miscomputes the offset would corrupt the
        // document rather than merely lose styling, so fall back to the plain
        // replacement instead of trapping on a bad range.
        if NSMaxRange(target) <= replacement.length {
            replacement.replaceCharacters(in: target, with: carried)
        }
        storage.replaceCharacters(in: range, with: replacement)
        tv.didChangeText()
        return true
    }

    private func unwrapToken(_ token: MarkdownToken, leftReplacement: String, rightReplacement: String) {
        guard let tv = textView else { return }
        let nsText = tv.string as NSString
        let content = nsText.substring(with: token.contentRange)
        let newText = leftReplacement + content + rightReplacement
        guard replacePreservingAttributes(
            in: token.range,
            with: newText,
            retaining: token.contentRange,
            at: (leftReplacement as NSString).length
        ) else { return }
        let newSelectionLocation = token.range.location + (leftReplacement as NSString).length
        tv.setSelectedRange(NSRange(location: newSelectionLocation, length: (content as NSString).length))
    }

    /// Matches a task-list prefix on a line body:
    /// group 1 = leading indent, group 2 = marker + checkbox + trailing space/tab (or end-of-line).
    private static let taskListPrefixRegex = try! NSRegularExpression(
        pattern: #"^([ \t]*)((?:[-•*+]|\d+[.)])[ \t]+\[[ xX]\](?:[ \t]|$))"#
    )
    /// Matches a non-task unordered list prefix on a line body:
    /// group 1 = leading indent, group 2 = bullet marker + space/tab.
    private static let unorderedListPrefixRegex = try! NSRegularExpression(
        pattern: #"^([ \t]*)([-•*+][ \t]+)"#
    )
    /// Matches an ordered list prefix on a line body:
    /// group 1 = leading indent, group 2 = digits + `.`/`)` + space/tab.
    private static let orderedListPrefixRegex = try! NSRegularExpression(
        pattern: #"^([ \t]*)(\d+[.)][ \t]+)"#
    )

    private func clampedSelectionRange(_ range: NSRange, in nsText: NSString) -> NSRange {
        let loc = min(max(range.location, 0), nsText.length)
        let len = min(max(range.length, 0), nsText.length - loc)
        return NSRange(location: loc, length: len)
    }

    private func lineBodyString(from rawLine: String) -> String {
        if rawLine.hasSuffix("\r\n") {
            return String(rawLine.dropLast(2))
        }
        if rawLine.hasSuffix("\n") || rawLine.hasSuffix("\r") {
            return String(rawLine.dropLast(1))
        }
        return rawLine
    }

    private func firstSelectedLineBody(in nsText: NSString, range: NSRange) -> String {
        let safeRange = clampedSelectionRange(range, in: nsText)
        let lineRange = nsText.lineRange(for: NSRange(location: safeRange.location, length: 0))
        return lineBodyString(from: nsText.substring(with: lineRange))
    }

    func isSelectionStrikethrough(in textView: NSTextView) -> Bool {
        isSelectionStrikethrough(in: textView.string as NSString, range: textView.selectedRange())
    }

    func isSelectionInlineCode(in textView: NSTextView) -> Bool {
        isSelectionInlineCode(in: textView.string as NSString, range: textView.selectedRange())
    }

    func currentSelectionHeadingLevel(in nsText: NSString, range: NSRange) -> Int {
        let lineBody = firstSelectedLineBody(in: nsText, range: range)
        let trimmed = lineBody.drop(while: { $0 == " " || $0 == "\t" })
        var level = 0
        for ch in trimmed {
            if ch == "#" {
                level += 1
                if level > 6 { return 0 }
            } else {
                break
            }
        }
        guard (1...6).contains(level) else { return 0 }
        let rest = trimmed.dropFirst(level)
        return (rest.first == " " || rest.first == "\t") ? level : 0
    }

    func currentSelectionHeadingLevel(in textView: NSTextView) -> Int {
        currentSelectionHeadingLevel(in: textView.string as NSString, range: textView.selectedRange())
    }

    func isSelectionHeading(level: Int, in nsText: NSString, range: NSRange) -> Bool {
        currentSelectionHeadingLevel(in: nsText, range: range) == level
    }

    func isSelectionTaskList(in nsText: NSString, range: NSRange) -> Bool {
        let body = firstSelectedLineBody(in: nsText, range: range)
        let nsBody = body as NSString
        return Self.taskListPrefixRegex.firstMatch(
            in: body,
            options: [],
            range: NSRange(location: 0, length: nsBody.length)
        ) != nil
    }

    func isSelectionTaskList(in textView: NSTextView) -> Bool {
        isSelectionTaskList(in: textView.string as NSString, range: textView.selectedRange())
    }

    func isSelectionUnorderedList(in nsText: NSString, range: NSRange) -> Bool {
        guard !isSelectionTaskList(in: nsText, range: range) else { return false }
        let body = firstSelectedLineBody(in: nsText, range: range)
        let nsBody = body as NSString
        return Self.unorderedListPrefixRegex.firstMatch(
            in: body,
            options: [],
            range: NSRange(location: 0, length: nsBody.length)
        ) != nil
    }

    func isSelectionUnorderedList(in textView: NSTextView) -> Bool {
        isSelectionUnorderedList(in: textView.string as NSString, range: textView.selectedRange())
    }

    func isSelectionOrderedList(in nsText: NSString, range: NSRange) -> Bool {
        guard !isSelectionTaskList(in: nsText, range: range) else { return false }
        let body = firstSelectedLineBody(in: nsText, range: range)
        let nsBody = body as NSString
        return Self.orderedListPrefixRegex.firstMatch(
            in: body,
            options: [],
            range: NSRange(location: 0, length: nsBody.length)
        ) != nil
    }

    func isSelectionOrderedList(in textView: NSTextView) -> Bool {
        isSelectionOrderedList(in: textView.string as NSString, range: textView.selectedRange())
    }

    func isSelectionList(in nsText: NSString, range: NSRange) -> Bool {
        isSelectionTaskList(in: nsText, range: range)
            || isSelectionUnorderedList(in: nsText, range: range)
            || isSelectionOrderedList(in: nsText, range: range)
    }

    func isSelectionBlockquote(in nsText: NSString, range: NSRange) -> Bool {
        let body = firstSelectedLineBody(in: nsText, range: range)
        let trimmed = body.drop(while: { $0 == " " || $0 == "\t" })
        return trimmed.hasPrefix("> ") || trimmed == ">"
    }

    func isSelectionBlockquote(in textView: NSTextView) -> Bool {
        isSelectionBlockquote(in: textView.string as NSString, range: textView.selectedRange())
    }

    private func applyHeading(level: Int) {
        guard let tv = textView else { return }
        let nsText = tv.string as NSString
        let range = tv.selectedRange()
        let lineRange = nsText.lineRange(for: range)
        let originalLine = nsText.substring(with: lineRange)
        // lineRange(for:) includes the trailing line terminator; preserve it so
        // applying a heading to a non-final line doesn't swallow the newline and
        // merge the line with the next one (mirrors applyList's suffix handling).
        let suffix = originalLine.hasSuffix("\r\n") ? "\r\n" : (originalLine.hasSuffix("\n") ? "\n" : "")
        let lineBody = suffix.isEmpty ? originalLine : String(originalLine.dropLast(suffix.count))
        let trimmedLeading = String(lineBody.drop(while: { $0 == " " || $0 == "\t" }))
        let prefix = String(repeating: "#", count: level) + " "
        let alreadyHasPrefix = trimmedLeading.hasPrefix(prefix)
        let content: String
        let appliedPrefix: String
        if alreadyHasPrefix {
            // Toggle OFF back to plain paragraph.
            content = String(trimmedLeading.dropFirst(prefix.count))
            appliedPrefix = ""
        } else {
            var stripped = trimmedLeading
            while stripped.hasPrefix("#") { stripped.removeFirst() }
            content = String(stripped.drop(while: { $0 == " " || $0 == "\t" }))
            appliedPrefix = prefix
        }
        let newLine = appliedPrefix + content + suffix
        // `content` is a verbatim slice of the line — locate it so its styling,
        // and any wiki link inside it, survives the rewrite.
        let nsOriginal = originalLine as NSString
        let contentNSLen = (content as NSString).length
        let suffixNSLen = (suffix as NSString).length
        let contentLocInOriginal = nsOriginal.length - suffixNSLen - contentNSLen
        let retained = (contentNSLen > 0 && contentLocInOriginal >= 0)
            ? NSRange(location: lineRange.location + contentLocInOriginal, length: contentNSLen)
            : NSRange(location: lineRange.location, length: 0)
        let appliedPrefixLen = (appliedPrefix as NSString).length
        guard replacePreservingAttributes(
            in: lineRange,
            with: newLine,
            retaining: retained,
            at: appliedPrefixLen
        ) else { return }
        let newSel = NSRange(location: lineRange.location + appliedPrefixLen, length: contentNSLen)
        tv.setSelectedRange(newSel)
    }

    @objc func didMarkdownHeading(_ sender: NSMenuItem) {
        applyHeading(level: sender.tag)
    }

    private func applyList(prefix: String) {
        guard let tv = textView else { return }
        let nsText = tv.string as NSString
        let selRange = tv.selectedRange()
        let startLine = nsText.lineRange(for: selRange)
        let originalLine = nsText.substring(with: startLine)
        let suffix = originalLine.hasSuffix("\r\n") ? "\r\n" : (originalLine.hasSuffix("\n") ? "\n" : "")
        let lineText = suffix.isEmpty ? originalLine : String(originalLine.dropLast(suffix.count))
        let alreadyHasPrefix = lineText.hasPrefix(prefix)
        let content: String
        let appliedPrefix: String
        if alreadyHasPrefix {
            // Toggle OFF back to plain text.
            content = String(lineText.dropFirst(prefix.count))
            appliedPrefix = ""
        } else {
            content = lineText
            appliedPrefix = prefix
        }
        let replacement = appliedPrefix + content + suffix
        // See applyHeading: `content` survives verbatim, so its attributes must
        // travel with it or a wiki link on this line loses its UUID.
        let nsOriginal = originalLine as NSString
        let contentNSLen = (content as NSString).length
        let suffixNSLen = (suffix as NSString).length
        let contentLocInOriginal = nsOriginal.length - suffixNSLen - contentNSLen
        let retained = (contentNSLen > 0 && contentLocInOriginal >= 0)
            ? NSRange(location: startLine.location + contentLocInOriginal, length: contentNSLen)
            : NSRange(location: startLine.location, length: 0)
        let appliedPrefixLen = (appliedPrefix as NSString).length
        guard replacePreservingAttributes(
            in: startLine,
            with: replacement,
            retaining: retained,
            at: appliedPrefixLen
        ) else { return }
        let newSel = NSRange(location: startLine.location + appliedPrefixLen, length: contentNSLen)
        tv.setSelectedRange(newSel)
    }

    @objc func didMarkdownUnorderedList(_ sender: Any?) {
        applyList(prefix: "- ")
    }

    @objc func didMarkdownOrderedList(_ sender: Any?) {
        applyList(prefix: "1. ")
    }

    /// Toggles GFM task list (`- [ ] `) across the selected line(s) by editing
    /// only leading prefixes so inline attributes (including `.wikiLinkID`) stay
    /// intact. Toggles off `- [ ] ` / `- [x] ` when all selected content lines
    /// are already task items, and switches cleanly from `- ` / `1. ` prefixes.
    @objc func didMarkdownTaskList(_ sender: Any?) {
        guard let tv = textView, let storage = tv.textStorage else { return }
        let nsText = tv.string as NSString
        let selRange = clampedSelectionRange(tv.selectedRange(), in: nsText)
        let blockRange = nsText.lineRange(for: selRange)

        var lineRanges: [NSRange] = []
        if blockRange.length == 0 {
            lineRanges.append(blockRange)
        } else {
            var cursor = blockRange.location
            let blockEnd = NSMaxRange(blockRange)
            while cursor < blockEnd {
                let lineRange = nsText.lineRange(for: NSRange(location: cursor, length: 0))
                lineRanges.append(lineRange)
                let next = NSMaxRange(lineRange)
                if next <= cursor { break }
                cursor = next
            }
        }
        guard !lineRanges.isEmpty else { return }

        struct LineInfo {
            let range: NSRange
            let body: String
            let indentLength: Int
            let taskPrefixRange: NSRange?
            let otherListPrefixRange: NSRange?
            var isBlank: Bool { body.trimmingCharacters(in: .whitespaces).isEmpty }
        }

        let lines: [LineInfo] = lineRanges.map { lineRange in
            let body = lineBodyString(from: nsText.substring(with: lineRange))
            let nsBody = body as NSString
            let bodyFullRange = NSRange(location: 0, length: nsBody.length)

            var indentLength = 0
            while indentLength < nsBody.length {
                let ch = nsBody.character(at: indentLength)
                if ch == 0x20 || ch == 0x09 {
                    indentLength += 1
                } else {
                    break
                }
            }

            if let match = Self.taskListPrefixRegex.firstMatch(in: body, options: [], range: bodyFullRange) {
                let local = match.range(at: 2)
                let global = NSRange(location: lineRange.location + local.location, length: local.length)
                return LineInfo(
                    range: lineRange,
                    body: body,
                    indentLength: indentLength,
                    taskPrefixRange: global,
                    otherListPrefixRange: nil
                )
            }
            if let match = Self.unorderedListPrefixRegex.firstMatch(in: body, options: [], range: bodyFullRange)
                ?? Self.orderedListPrefixRegex.firstMatch(in: body, options: [], range: bodyFullRange) {
                let local = match.range(at: 2)
                let global = NSRange(location: lineRange.location + local.location, length: local.length)
                return LineInfo(
                    range: lineRange,
                    body: body,
                    indentLength: indentLength,
                    taskPrefixRange: nil,
                    otherListPrefixRange: global
                )
            }
            return LineInfo(
                range: lineRange,
                body: body,
                indentLength: indentLength,
                taskPrefixRange: nil,
                otherListPrefixRange: nil
            )
        }

        let hasNonBlankLines = lines.contains { !$0.isBlank }
        let targetLines = hasNonBlankLines ? lines.filter { !$0.isBlank } : lines
        let allAreTaskItems = !targetLines.isEmpty && targetLines.allSatisfy { $0.taskPrefixRange != nil }

        var edits: [(range: NSRange, replacement: String)] = []
        if allAreTaskItems {
            for line in targetLines {
                if let prefixRange = line.taskPrefixRange {
                    edits.append((prefixRange, ""))
                }
            }
        } else {
            for line in targetLines {
                if line.taskPrefixRange != nil {
                    continue
                } else if let otherPrefix = line.otherListPrefixRange {
                    edits.append((otherPrefix, "- [ ] "))
                } else {
                    edits.append((NSRange(location: line.range.location + line.indentLength, length: 0), "- [ ] "))
                }
            }
        }
        guard !edits.isEmpty else { return }

        let reversedEdits = Array(edits.reversed())
        let orderedRanges = reversedEdits.map { NSValue(range: $0.range) }
        let replacements = reversedEdits.map(\.replacement)

        tv.breakUndoCoalescing()
        isProgrammaticEdit = true
        defer { isProgrammaticEdit = false }
        guard tv.shouldChangeText(inRanges: orderedRanges, replacementStrings: replacements) else { return }
        storage.beginEditing()
        for edit in reversedEdits {
            storage.replaceCharacters(in: edit.range, with: edit.replacement)
        }
        storage.endEditing()
        tv.didChangeText()
        tv.undoManager?.setActionName("Task List")
        tv.breakUndoCoalescing()

        func adjustedLocation(_ originalLoc: Int) -> Int {
            var runningDelta = 0
            for edit in edits {
                let editEnd = NSMaxRange(edit.range)
                let replLen = (edit.replacement as NSString).length
                let delta = replLen - edit.range.length
                if originalLoc < edit.range.location {
                    break
                } else if originalLoc == edit.range.location {
                    if edit.range.length == 0 {
                        runningDelta += delta
                    }
                    break
                } else if originalLoc >= editEnd {
                    runningDelta += delta
                } else {
                    return edit.range.location + runningDelta + replLen
                }
            }
            return originalLoc + runningDelta
        }

        let newDocLen = (tv.string as NSString).length
        let newStart = min(max(adjustedLocation(selRange.location), 0), newDocLen)
        let newEnd = min(max(adjustedLocation(NSMaxRange(selRange)), newStart), newDocLen)
        let newSelection = NSRange(location: newStart, length: newEnd - newStart)
        tv.setSelectedRange(newSelection)
        updateSelectionStates(tv)
    }

    @objc func didMarkdownBold(_ sender: Any?) {
        guard let tv = textView else { return }
        let range = tv.selectedRange()

        if let token = enclosingBoldToken(for: range, in: tv.string) {
            // Toggle off: bold → plain, boldItalic → italic.
            let (left, right) = token.kind == .boldItalic ? ("*", "*") : ("", "")
            unwrapToken(token, leftReplacement: left, rightReplacement: right)
            return
        }

        if range.length == 0, let wr = wordRange(at: range.location, in: tv.string as NSString), wr.length > 0 {
            let cursorOffset = range.location - wr.location
            wrapWordRange(wr, with: "**", cursorOffset: cursorOffset)
            return
        }

        if range.length == 0 {
            insertEmptyMarkers("**")
            return
        }

        wrapSelection(with: "**")
    }

    @objc func didMarkdownItalic(_ sender: Any?) {
        guard let tv = textView else { return }
        let range = tv.selectedRange()

        if let token = enclosingItalicToken(for: range, in: tv.string) {
            // Toggle off: italic → plain, boldItalic → bold.
            let (left, right) = token.kind == .boldItalic ? ("**", "**") : ("", "")
            unwrapToken(token, leftReplacement: left, rightReplacement: right)
            return
        }

        if range.length == 0, let wr = wordRange(at: range.location, in: tv.string as NSString), wr.length > 0 {
            let cursorOffset = range.location - wr.location
            wrapWordRange(wr, with: "*", cursorOffset: cursorOffset)
            return
        }

        if range.length == 0 {
            insertEmptyMarkers("*")
            return
        }

        wrapSelection(with: "*")
    }

    @objc func didMarkdownHighlight(_ sender: Any?) {
        guard let tv = textView else { return }
        let range = tv.selectedRange()

        if let token = enclosingHighlightToken(for: range, in: tv.string) {
            unwrapToken(token, leftReplacement: "", rightReplacement: "")
            return
        }

        if range.length == 0 {
            insertEmptyMarkers("==")
            return
        }

        wrapSelection(with: "==")
    }

    @objc func didMarkdownStrikethrough(_ sender: Any?) {
        guard let tv = textView else { return }
        let range = tv.selectedRange()

        if let token = enclosingToken(of: .extensionSpan(StrikethroughExtension.identifier), for: range, in: tv.string) {
            unwrapToken(token, leftReplacement: "", rightReplacement: "")
            return
        }

        if range.length == 0, let wr = wordRange(at: range.location, in: tv.string as NSString), wr.length > 0 {
            let cursorOffset = range.location - wr.location
            wrapWordRange(wr, with: "~~", cursorOffset: cursorOffset)
            return
        }

        if range.length == 0 {
            insertEmptyMarkers("~~")
            return
        }

        wrapSelection(with: "~~")
    }

    @objc func didMarkdownInlineCode(_ sender: Any?) {
        guard let tv = textView else { return }
        let range = tv.selectedRange()

        if let token = enclosingToken(of: .inlineCode, for: range, in: tv.string) {
            unwrapToken(token, leftReplacement: "", rightReplacement: "")
            return
        }

        if range.length == 0, let wr = wordRange(at: range.location, in: tv.string as NSString), wr.length > 0 {
            let cursorOffset = range.location - wr.location
            wrapWordRange(wr, with: "`", cursorOffset: cursorOffset)
            return
        }

        if range.length == 0 {
            insertEmptyMarkers("`")
            return
        }

        wrapSelection(with: "`")
    }

    /// Toggles the `> ` prefix by editing only the prefix, leaving every
    /// attribute on the rest of the line untouched. It used to replace the whole
    /// line to add two characters, which is how it stripped wiki-link UUIDs.
    @objc func didMarkdownBlockquote(_ sender: Any?) {
        guard let tv = textView else { return }
        let nsText = tv.string as NSString
        let range = tv.selectedRange()
        let lineRange = nsText.lineRange(for: range)
        let originalLine = nsText.substring(with: lineRange)

        if originalLine.hasPrefix("> ") {
            let prefixRange = NSRange(location: lineRange.location, length: 2)
            if tv.shouldChangeText(in: prefixRange, replacementString: "") {
                tv.replaceCharacters(in: prefixRange, with: "")
                tv.didChangeText()
                let newLoc = max(lineRange.location, range.location - 2)
                tv.setSelectedRange(NSRange(location: newLoc, length: 0))
            }
        } else {
            let insertRange = NSRange(location: lineRange.location, length: 0)
            if tv.shouldChangeText(in: insertRange, replacementString: "> ") {
                tv.replaceCharacters(in: insertRange, with: "> ")
                tv.didChangeText()
                tv.setSelectedRange(NSRange(location: range.location + 2, length: range.length))
            }
        }
    }

    @objc func didMarkdownLink(_ sender: Any?) {
        guard let tv = textView else { return }
        let range = tv.selectedRange()
        let userInfo = (sender as? Notification)?.userInfo ?? (sender as? NSNotification)?.userInfo
        let url = (userInfo?["url"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let title = (userInfo?["title"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)

        if range.length > 0 {
            if !title.isEmpty {
                let newText = "[\(title)](\(url))"
                if tv.shouldChangeText(in: range, replacementString: newText) {
                    tv.replaceCharacters(in: range, with: newText)
                    tv.didChangeText()
                    tv.setSelectedRange(NSRange(location: range.location + (newText as NSString).length, length: 0))
                }
            } else {
                let nsText = tv.string as NSString
                let selected = nsText.substring(with: range)
                let newText = "[\(selected)](\(url))"
                // The selected text becomes the link label and survives verbatim.
                guard replacePreservingAttributes(
                    in: range,
                    with: newText,
                    retaining: range,
                    at: 1 // past the opening "["
                ) else { return }
                tv.setSelectedRange(NSRange(location: range.location + (newText as NSString).length, length: 0))
            }
        } else {
            let label = !title.isEmpty ? title : url
            let insertion = "[\(label)](\(url))"
            if tv.shouldChangeText(in: range, replacementString: insertion) {
                tv.replaceCharacters(in: range, with: insertion)
                tv.didChangeText()
                let caretOffset = label.isEmpty ? 1 : (insertion as NSString).length
                tv.setSelectedRange(NSRange(location: range.location + caretOffset, length: 0))
            }
        }
    }

    @objc func didMarkdownCodeBlock(_ sender: Any?) {
        guard let tv = textView else { return }
        let range = tv.selectedRange()
        let nsText = tv.string as NSString
        let lineRange = nsText.lineRange(for: range)
        let prefix = range.location > lineRange.location ? "\n" : ""
        let insertion = "\(prefix)```\n\n```\n"
        if tv.shouldChangeText(in: range, replacementString: insertion) {
            tv.replaceCharacters(in: range, with: insertion)
            tv.didChangeText()
            let cursorLoc = range.location + (prefix as NSString).length + 4
            tv.setSelectedRange(NSRange(location: cursorLoc, length: 0))
        }
    }

    @objc func didMarkdownHorizontalRule(_ sender: Any?) {
        guard let tv = textView else { return }
        let range = tv.selectedRange()
        let nsText = tv.string as NSString
        let lineRange = nsText.lineRange(for: range)
        let prefix = range.location > lineRange.location ? "\n" : ""
        let insertion = "\(prefix)---\n"
        if tv.shouldChangeText(in: range, replacementString: insertion) {
            tv.replaceCharacters(in: range, with: insertion)
            tv.didChangeText()
            let cursorLoc = range.location + (insertion as NSString).length
            tv.setSelectedRange(NSRange(location: cursorLoc, length: 0))
        }
    }

    @objc func didMarkdownImage(_ sender: Any?) {
        guard let tv = textView else { return }
        let range = tv.selectedRange()
        let url = (sender as? NSNotification)?.userInfo?["url"] as? String ?? ""
        let insertion = "![](\(url))"
        if tv.shouldChangeText(in: range, replacementString: insertion) {
            tv.replaceCharacters(in: range, with: insertion)
            tv.didChangeText()
            tv.setSelectedRange(NSRange(location: range.location + (insertion as NSString).length, length: 0))
        }
    }

    /// Wraps the range with markers while preserving the cursor's relative
    /// offset within the original text. For example `wo|rd` with `**`
    /// becomes `**wo|rd**`.
    private func wrapWordRange(_ range: NSRange, with marker: String, cursorOffset: Int) {
        guard let tv = textView else { return }
        let nsText = tv.string as NSString
        let original = nsText.substring(with: range)
        let newText = marker + original + marker
        let markerLen = (marker as NSString).length
        guard replacePreservingAttributes(
            in: range,
            with: newText,
            retaining: range,
            at: markerLen
        ) else { return }
        tv.setSelectedRange(NSRange(location: range.location + markerLen + cursorOffset, length: 0))
    }

    private func insertEmptyMarkers(_ marker: String) {
        guard let tv = textView else { return }
        let range = tv.selectedRange()
        let insertion = marker + marker
        if tv.shouldChangeText(in: range, replacementString: insertion) {
            tv.replaceCharacters(in: range, with: insertion)
            tv.didChangeText()
            tv.setSelectedRange(NSRange(location: range.location + (marker as NSString).length, length: 0))
        }
    }

    private func wrapSelection(with marker: String) {
        guard let tv = textView else { return }
        let nsText = tv.string as NSString
        let range = tv.selectedRange()
        let original = nsText.substring(with: range)
        let leadingWS = original.prefix { $0.isWhitespace }.count
        let trailingWS = original.reversed().prefix { $0.isWhitespace }.count
        let coreStart = original.index(original.startIndex, offsetBy: leadingWS)
        let coreEnd = original.index(original.endIndex, offsetBy: -trailingWS)
        let core = coreStart <= coreEnd ? String(original[coreStart..<coreEnd]) : ""
        let leading = String(original[..<coreStart])
        let trailing = String(original[coreEnd...])
        let newText = leading + marker + core + marker + trailing
        // Only the markers are new; `core` is the user's text and keeps its
        // attributes, including a wiki link's UUID if the selection spans one.
        let leadingLen = (leading as NSString).length
        let markerLen = (marker as NSString).length
        let coreLen = (core as NSString).length
        let coreOldRange = NSRange(location: range.location + leadingLen,
                                   length: coreLen)
        guard replacePreservingAttributes(
            in: range,
            with: newText,
            retaining: coreOldRange,
            at: leadingLen + markerLen
        ) else { return }
        let newRange = NSRange(location: range.location + leadingLen + markerLen, length: coreLen)
        tv.setSelectedRange(newRange)
    }
}

// Menu Item Validation (checkmark state) removed together with the built-in menu —
// engine ships no UI. Expose the isSelection* checks as a query API if embedders
// need menu state.
