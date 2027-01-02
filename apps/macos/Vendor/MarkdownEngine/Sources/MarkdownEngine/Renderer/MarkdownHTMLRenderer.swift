//
//  MarkdownHTMLRenderer.swift
//  MarkdownEngine
//
//  Created by Luca Chen on 09.07.26.
//
//  A clean Markdown → HTML fragment renderer. The editor's NSTextStorage holds
//  RAW markdown styled in place (syntax markers merely colored, thematic breaks
//  drawn by a layout fragment, tables as image attachments), so the default copy
//  serializes junk. This walks the semantic `DocumentAST` and emits a clean HTML
//  fragment — a sequence of block elements, no <html>/<body> wrapper — that the
//  copy override wraps and places on the pasteboard.
//

import Foundation

public enum MarkdownHTMLRenderer {

    /// Render `markdown` to an HTML fragment (block elements joined by newlines).
    /// `extensions` render their spans (e.g. `<mark>` for highlight); an
    /// unregistered extension's syntax stays literal text.
    public static func html(
        from markdown: String,
        extensions: [any MarkdownExtension] = [],
        directives: [any MarkdownDirective] = [],
        directiveSettings: DirectiveRegistrySettings = .default
    ) -> String {
        let ns = markdown as NSString
        let env = Env(registry: ExtensionRegistry(
                          extensions: extensions,
                          directives: DirectiveRegistry(directives: directives, settings: directiveSettings)
                      ),
                      byID: {
                          var out: [String: any MarkdownExtension] = [:]
                          for ext in extensions { out[ext.id] = ext }
                          return out
                      }(),
                      directivesByID: {
                          var out: [String: any MarkdownDirective] = [:]
                          for directive in directives { out[directive.id] = directive }
                          return out
                      }())
        let blocks = DocumentAST.parse(markdown, registry: env.registry)
        let pieces = blocks.compactMap { block(for: $0, ns: ns, env: env) }
        return pieces.joined(separator: "\n")
    }

    /// Extension lookup threaded through the render walk.
    private struct Env {
        let registry: ExtensionRegistry
        let byID: [String: any MarkdownExtension]
        var directivesByID: [String: any MarkdownDirective] = [:]
        static let empty = Env(registry: .empty, byID: [:])

        /// The directive behind an AST node id, or nil when the node is an
        /// ordinary extension span.
        func directive(forNodeID nodeID: String) -> (any MarkdownDirective)? {
            DirectiveRegistry.directiveID(forNodeID: nodeID).flatMap { directivesByID[$0] }
        }
    }

    /// Render a directive node: arguments are recovered from the prefix marker,
    /// exactly as the styler does, so HTML and on-screen styling can never
    /// disagree about what was passed.
    private static func directiveHTML(
        _ directive: any MarkdownDirective,
        node: ExtensionInlineNode,
        bodyHTML: String,
        ns: NSString
    ) -> String {
        let prefix = node.markers.first ?? node.range
        let arguments = DirectiveArguments(
            parsing: DirectiveScanner.argumentsRange(inPrefix: prefix, of: ns),
            in: ns,
            schema: directive.syntax.parameters
        )
        return directive.html(arguments: arguments, bodyHTML: bodyHTML)
    }

    // MARK: - Blocks

    private static func block(for node: BlockNode, ns: NSString, env: Env) -> String? {
        switch node {
        case .heading(let level, _, _, let inlines):
            let l = min(max(level, 1), 6)
            return "<h\(l)>\(renderInlines(inlines, ns: ns, env: env))</h\(l)>"

        case .paragraph(_, let inlines):
            return "<p>\(renderInlines(inlines, ns: ns, env: env))</p>"

        case .blockquote(let range, _):
            return renderBlockquote(range: range, ns: ns, env: env)

        case .list(_, let items):
            return renderList(items: items, ns: ns, env: env)

        case .codeBlock(let range):
            return renderCodeBlock(range: range, ns: ns)

        case .blockLatex(let range):
            return "<pre>\(escape(ns.substring(with: range).trimmingCharacters(in: .newlines)))</pre>"

        case .table(let range):
            return renderTable(range: range, ns: ns)

        case .thematicBreak:
            return "<hr>"

        case .blank:
            return nil

        case .ext(let node):
            guard let ext = env.byID[node.extensionID] else {
                return "<p>\(escape(ns.substring(with: node.range).trimmingCharacters(in: .newlines)))</p>"
            }
            // Content lines are separate lines of one block — keep them as
            // <br> breaks so multi-line bodies don't collapse to one line.
            let inner = renderInlines(node.inlines, ns: ns, env: env)
                .trimmingCharacters(in: .newlines)
                .replacingOccurrences(of: "\n", with: "<br>\n")
            return ext.html(childrenHTML: inner)
        }
    }

    /// Blockquote inlines are parsed over the block range *including* the `> `
    /// markers, so strip the markers per line and re-parse the content clean.
    private static func renderBlockquote(range: NSRange, ns: NSString, env: Env) -> String {
        let raw = ns.substring(with: range)
        let stripped = raw
            .components(separatedBy: "\n")
            .map(stripQuoteMarkers)
            .filter { !$0.isEmpty }
            .joined(separator: "\n")
        let inlines = InlineParser.parse(stripped, registry: env.registry)
        return "<blockquote>\(renderInlines(inlines, ns: stripped as NSString, env: env))</blockquote>"
    }

    /// Drop leading indent (≤3 spaces/tabs) then one-or-more `>` each with an
    /// optional trailing space, matching the block styler's marker scan.
    static func stripQuoteMarkers(_ line: String) -> String {
        var s = Substring(line)
        var indent = 0
        while let c = s.first, c == " " || c == "\t", indent < 3 { s = s.dropFirst(); indent += 1 }
        while s.first == ">" {
            s = s.dropFirst()
            if s.first == " " || s.first == "\t" { s = s.dropFirst() }
        }
        return String(s)
    }

    /// Emit `<ul>`/`<ol>` groups, switching container when ordered-ness flips
    /// and opening a nested list inside the preceding `<li>` when an item is
    /// indented deeper.
    private static func renderList(items: [ListItem], ns: NSString, env: Env) -> String {
        var index = 0
        // The shallowest item is the outer level: starting at the FIRST item's
        // indent dropped every shallower item after it (a copy opening on a sub-item).
        return renderListLevel(items, &index, indent: items.map(\.indent).min() ?? 0, ns: ns, env: env)
    }

    /// One nesting level, consuming items until one is shallower than `indent`.
    ///
    /// `ListItem.indent` counts raw leading space/tab CHARACTERS, not levels,
    /// so depth is read as a stack (deeper pushes, shallower pops) instead of
    /// divided by a fixed unit — a tab-indented, a 2-space and a 4-space list
    /// then all nest the same way.
    private static func renderListLevel(_ items: [ListItem], _ index: inout Int,
                                        indent: Int, ns: NSString, env: Env) -> String {
        var out: [String] = []
        var currentOrdered: Bool?
        var buffer: [String] = []
        // The numbers the editor shows, said only where HTML would count otherwise.
        var count = OrderedListCount()
        var start = 1
        var expected = 1

        func flush() {
            guard let ordered = currentOrdered, !buffer.isEmpty else { return }
            let tag = ordered ? "ol" : "ul"
            let from = ordered && start != 1 ? " start=\"\(start)\"" : ""
            out.append("<\(tag)\(from)>\n" + buffer.joined(separator: "\n") + "\n</\(tag)>")
            buffer.removeAll()
        }

        while index < items.count {
            let item = items[index]
            if item.indent < indent { break }
            if item.indent > indent {
                let sub = renderListLevel(items, &index, indent: item.indent, ns: ns, env: env)
                // The sublist belongs INSIDE the item it hangs under, before
                // that item's `</li>`. A deeper item with nothing above it
                // (a document opening on an indented bullet) stands alone.
                if let last = buffer.last, last.hasSuffix("</li>") {
                    buffer[buffer.count - 1] = String(last.dropLast(5)) + "\n" + sub + "\n</li>"
                } else {
                    flush()
                    out.append(sub)
                }
                continue
            }
            if currentOrdered != item.ordered {
                flush()
                currentOrdered = item.ordered
                count = OrderedListCount()
            }
            var value: Int?
            if item.ordered, let written = item.number {
                let number = count.next(written)
                if buffer.isEmpty { start = number } else if number != expected { value = number }
                expected = number &+ 1
            }
            buffer.append(listItem(item, value: value, ns: ns, env: env))
            index += 1
        }
        flush()
        return out.joined(separator: "\n")
    }

    private static func listItem(_ item: ListItem, value: Int?, ns: NSString, env: Env) -> String {
        let content = renderInlines(item.inlines, ns: ns, env: env)
        let li = value.map { "<li value=\"\($0)\">" } ?? "<li>"
        if item.checkbox != nil {
            // GFM task markup so markdown consumers (Obsidian etc.) restore
            // `- [ ]` on paste. Rich targets get this stripped to a plain
            // bullet by the pasteboard writer (user's call).
            let box = item.checked
                ? "<input type=\"checkbox\" checked disabled> "
                : "<input type=\"checkbox\" disabled> "
            return "\(li)\(box)\(content)</li>"
        }
        return "\(li)\(content)</li>"
    }

    /// Fenced code: drop the opening ```lang / closing ``` fence lines, escape body.
    private static func renderCodeBlock(range: NSRange, ns: NSString) -> String {
        let raw = ns.substring(with: range)
        var lines = raw.components(separatedBy: "\n")
        if lines.last == "" { lines.removeLast() }   // drop trailing-newline artifact

        let language = fenceLanguage(lines.first ?? "")
        var body = Array(lines.dropFirst())
        if let last = body.last, isFenceLine(last) { body.removeLast() }

        let escaped = escape(body.joined(separator: "\n"))
        if let language, !language.isEmpty {
            return "<pre><code class=\"language-\(escape(language))\">\(escaped)</code></pre>"
        }
        return "<pre><code>\(escaped)</code></pre>"
    }

    /// The parser only produces column-0 backtick fences (BlockParser.isFence),
    /// so match that contract when stripping the closing fence line.
    private static func isFenceLine(_ line: String) -> Bool {
        line.hasPrefix("```")
    }

    /// Language info-string from an opening fence line (chars after the backticks).
    private static func fenceLanguage(_ line: String) -> String? {
        let lang = line.drop { $0 == "`" }.trimmingCharacters(in: .whitespaces)
        return lang.isEmpty ? nil : lang
    }

    private static func renderTable(range: NSRange, ns: NSString) -> String {
        let raw = ns.substring(with: range)
        guard let parsed = MarkdownStyler.parseTableSource(raw) else {
            return "<pre>\(escape(raw.trimmingCharacters(in: .newlines)))</pre>"
        }
        let head = parsed.header.map { "<th>\(escape($0))</th>" }.joined()
        let body = parsed.rows.map { row in
            "<tr>" + row.map { "<td>\(escape($0))</td>" }.joined() + "</tr>"
        }.joined()
        return "<table><thead><tr>\(head)</tr></thead><tbody>\(body)</tbody></table>"
    }

    // MARK: - Inlines

    /// `linkable` is false inside an explicit link's title text, where wrapping
    /// a URL-shaped run in its own anchor would nest `<a>` inside `<a>`.
    private static func renderInlines(_ nodes: [InlineNode], ns: NSString, env: Env, linkable: Bool = true) -> String {
        var out = ""
        for node in nodes { out += renderInline(node, ns: ns, env: env, linkable: linkable) }
        return out
    }

    private static func renderInline(_ node: InlineNode, ns: NSString, env: Env, linkable: Bool = true) -> String {
        switch node {
        case .text(let r):
            let s = ns.substring(with: r)
            return linkable ? escapeAndAutolink(s) : escape(s)

        case .code(_, let content):
            return "<code>\(escape(ns.substring(with: content)))</code>"

        case .emphasis(let kind, _, _, let children):
            let inner = renderInlines(children, ns: ns, env: env, linkable: linkable)
            switch kind {
            case .italic:     return "<em>\(inner)</em>"
            case .bold:       return "<strong>\(inner)</strong>"
            case .boldItalic: return "<strong><em>\(inner)</em></strong>"
            }

        case .link(_, _, let url, _, let children):
            let inner = renderInlines(children, ns: ns, env: env, linkable: false)
            if let safeURL = sanitizedLinkURL(ns.substring(with: url)) {
                return "<a href=\"\(escape(safeURL))\">\(inner)</a>"
            }
            return inner

        case .image(_, let alt, let url, _):
            let altText = escape(ns.substring(with: alt))
            if let safeURL = sanitizedImageURL(ns.substring(with: url)) {
                return "<img src=\"\(escape(safeURL))\" alt=\"\(altText)\">"
            }
            return altText

        case .wikiLink(_, let name, _, _):
            return escape(ns.substring(with: name))

        case .imageEmbed(_, let target, _):
            let rawTarget = ns.substring(with: target)
            let escapedTarget = escape(rawTarget)
            if let safeURL = sanitizedImageURL(rawTarget) {
                return "<img src=\"\(escape(safeURL))\" alt=\"\(escapedTarget)\">"
            }
            return escapedTarget

        case .ext(let node):
            // A self-contained directive has no body; a container's body is
            // its content range.
            if let directive = env.directive(forNodeID: node.extensionID) {
                let inner = node.markers.isEmpty
                    ? ""
                    : (node.children.isEmpty
                        ? escape(ns.substring(with: node.contentRange))
                        : renderInlines(node.children, ns: ns, env: env))
                return directiveHTML(directive, node: node, bodyHTML: inner, ns: ns)
            }
            guard let ext = env.byID[node.extensionID] else {
                return escape(ns.substring(with: node.range))   // unknown id → literal
            }
            let inner = node.children.isEmpty
                ? escape(ns.substring(with: node.contentRange))
                : renderInlines(node.children, ns: ns, env: env, linkable: linkable)
            return ext.html(childrenHTML: inner)

        case .inlineLatex(let range, _, _):
            return escape(ns.substring(with: range))

        case .escape(_, let character, _):
            return escape(ns.substring(with: character))
        }
    }

    // MARK: - URL Sanitization

    /// Returns a sanitized link URL suitable for `href`, or `nil` when the URL uses
    /// an unsafe or unsupported scheme (e.g. `javascript:`, `data:`, `file:`, `smb:`).
    /// Allows `https://`, `http://`, `mailto:`, relative `#...`, and relative `/...`
    /// (excluding protocol-relative `//...` and `/\...`).
    static func sanitizedLinkURL(_ raw: String) -> String? {
        var trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.count >= 2, trimmed.hasPrefix("<"), trimmed.hasSuffix(">") {
            trimmed = String(trimmed.dropFirst().dropLast()).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        guard !trimmed.isEmpty, !containsASCIIControl(trimmed) else { return nil }
        if trimmed.hasPrefix("#") {
            return trimmed
        }
        if trimmed.hasPrefix("/") {
            guard !trimmed.hasPrefix("//"), !trimmed.hasPrefix("/\\") else { return nil }
            return trimmed
        }
        guard let scheme = extractURLScheme(trimmed) else { return nil }
        switch scheme {
        case "https", "http":
            let afterScheme = trimmed.dropFirst(scheme.count)
            guard afterScheme.hasPrefix("://"), afterScheme.count > 3 else { return nil }
            return trimmed
        case "mailto":
            let afterScheme = trimmed.dropFirst(scheme.count)
            guard afterScheme.hasPrefix(":"), afterScheme.count > 1 else { return nil }
            return trimmed
        default:
            return nil
        }
    }

    /// Returns a sanitized image URL suitable for `img src`, or `nil` when unsafe.
    /// Allows only `https://...` and relative `/api/v1/uploads/...` (without `..` traversal).
    static func sanitizedImageURL(_ raw: String) -> String? {
        var trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.count >= 2, trimmed.hasPrefix("<"), trimmed.hasSuffix(">") {
            trimmed = String(trimmed.dropFirst().dropLast()).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        guard !trimmed.isEmpty, !containsASCIIControl(trimmed) else { return nil }
        if trimmed.hasPrefix("/api/v1/uploads/") {
            guard trimmed.count > "/api/v1/uploads/".count,
                  !trimmed.contains(".."),
                  !trimmed.contains("\\") else { return nil }
            return trimmed
        }
        guard let scheme = extractURLScheme(trimmed), scheme == "https" else { return nil }
        let afterScheme = trimmed.dropFirst(5)
        guard afterScheme.hasPrefix("://"), afterScheme.count > 3 else { return nil }
        return trimmed
    }

    private static func containsASCIIControl(_ s: String) -> Bool {
        s.unicodeScalars.contains { $0.value < 0x20 || $0.value == 0x7F }
    }

    private static func extractURLScheme(_ s: String) -> String? {
        guard let colon = s.firstIndex(of: ":") else { return nil }
        let prefix = s[..<colon]
        guard !prefix.isEmpty else { return nil }
        var iter = prefix.unicodeScalars.makeIterator()
        guard let first = iter.next(),
              (first.value >= 0x41 && first.value <= 0x5A)
                || (first.value >= 0x61 && first.value <= 0x7A) else {
            return nil
        }
        while let sc = iter.next() {
            let v = sc.value
            let ok = (v >= 0x41 && v <= 0x5A) || (v >= 0x61 && v <= 0x7A)
                || (v >= 0x30 && v <= 0x39) || v == 0x2B || v == 0x2D || v == 0x2E
            if !ok { return nil }
        }
        return String(prefix).lowercased()
    }

    // MARK: - Autolinking

    // Built once: rebuilding the detector per render is the styler's documented
    // 43ms trap (ENG-8g1b).
    private static let autoLinkDetector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue)

    /// Returns autolink matches whose resolved URLs pass `sanitizedLinkURL`.
    static func safeAutolinkMatches(in s: String) -> [(range: NSRange, url: String)] {
        guard let detector = autoLinkDetector else { return [] }
        let ns = s as NSString
        guard ns.length > 0 else { return [] }
        var results: [(range: NSRange, url: String)] = []
        for match in detector.matches(in: s, range: NSRange(location: 0, length: ns.length)) {
            guard let url = match.url,
                  let safeURL = sanitizedLinkURL(url.absoluteString) else { continue }
            results.append((range: match.range, url: safeURL))
        }
        return results
    }

    /// Escape a text run, wrapping bare URLs/emails in anchors. The editor's
    /// styler linkifies these via the same system detector, but rich-paste
    /// consumers (Mail, Outlook) take the pasteboard's HTML/RTF flavor verbatim
    /// and never run their own link detection on it — without a real `<a>` a
    /// URL that is clickable in the editor pastes as dead text. Code spans
    /// never reach this path (they are their own inline node), matching the
    /// styler's in-code exclusion.
    private static func escapeAndAutolink(_ s: String) -> String {
        let matches = safeAutolinkMatches(in: s)
        guard !matches.isEmpty else { return escape(s) }
        let ns = s as NSString

        var out = ""
        var cursor = 0
        for match in matches {
            out += escape(ns.substring(with: NSRange(location: cursor, length: match.range.location - cursor)))
            out += "<a href=\"\(escape(match.url))\">\(escape(ns.substring(with: match.range)))</a>"
            cursor = NSMaxRange(match.range)
        }
        out += escape(ns.substring(from: cursor))
        return out
    }

    // MARK: - Escaping

    private static func escape(_ s: String) -> String {
        var out = ""
        out.reserveCapacity(s.count)
        for ch in s {
            switch ch {
            case "&": out += "&amp;"
            case "<": out += "&lt;"
            case ">": out += "&gt;"
            case "\"": out += "&quot;"
            default: out.append(ch)
            }
        }
        return out
    }
}
