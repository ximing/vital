//
//  MarkdownPasteboardWriter.swift
//  MarkdownEngine
//
//  Created by Luca Chen on 09.07.26.
//
//  Writes a clean, multi-flavor representation of a raw markdown selection to
//  an NSPasteboard. The editor's storage holds RAW markdown styled in place,
//  so a default copy leaks syntax markers and drops thematic breaks. Here we
//  render the raw markdown to sanitized HTML (for web archive + HTML flavors),
//  build the RTF flavor directly from DocumentAST using pure AppKit
//  NSAttributedString (never invoking WebKit's HTML importer or loading any
//  subresources), and keep the raw markdown itself as the plain-text flavor.
//

import AppKit

enum MarkdownPasteboardWriter {
    /// Private flavor carrying the exact raw markdown of the selection. When one
    /// of our own editors pastes, it prefers this over the derived HTML so wiki
    /// links (`[[Name|UUID]]`), code, and every other construct round-trip
    /// byte-exact instead of being re-derived from the lossy HTML flavor.
    static let markdownType = NSPasteboard.PasteboardType("dev.markdownengine.raw-markdown")

    /// `markdown` is what the editor shows; `storageMarkdown` the same text as stored,
    /// links with their ids, for the private flavor (nil: the same).
    @MainActor
    static func write(markdown: String, storageMarkdown: String? = nil, to pasteboard: NSPasteboard,
                      extensions: [any MarkdownExtension] = [],
                      directives: [any MarkdownDirective] = [],
                      directiveSettings: DirectiveRegistrySettings = .default) {
        pasteboard.clearContents()

        // Always keep the raw markdown available as plain text.
        pasteboard.setString(markdown, forType: .string)

        // Also keep the exact raw markdown under our private flavor so our own
        // paste path can round-trip it losslessly.
        pasteboard.setString(storageMarkdown ?? markdown, forType: Self.markdownType)

        // Render the selection to sanitized HTML.
        let htmlBody = MarkdownHTMLRenderer.html(from: markdown, extensions: extensions,
                                                 directives: directives, directiveSettings: directiveSettings)
        // Rich targets (web archive + RTF) show task items as plain bullets
        // (user's call); the .html flavor keeps the GFM checkbox markup so
        // markdown apps (Obsidian etc.) restore `- [ ]` on paste.
        let richBody = stripTaskCheckboxes(htmlBody)
        let fullHTML = "<html><head><meta charset=\"utf-8\"></head><body>\(htmlBody)</body></html>"
        let richHTML = "<html><head><meta charset=\"utf-8\"></head><body>\(richBody)</body></html>"

        // Web archive built straight from our sanitized HTML.
        if let web = webArchiveData(html: richHTML) {
            pasteboard.setData(web, forType: NSPasteboard.PasteboardType("com.apple.webarchive"))
        }
        pasteboard.setData(Data(fullHTML.utf8), forType: .html)

        // Pure-AppKit RTF built directly from DocumentAST — never invokes
        // WebKit's NSAttributedString(html:) importer, eliminating network/file
        // subresource loads and WebKit overhead on ⌘C.
        let rtfAttr = rtfAttributedString(
            from: markdown,
            extensions: extensions,
            directives: directives,
            directiveSettings: directiveSettings
        )
        if rtfAttr.length > 0,
           let rtf = try? rtfAttr.data(
               from: NSRange(location: 0, length: rtfAttr.length),
               documentAttributes: [.documentType: NSAttributedString.DocumentType.rtf]
           ) {
            pasteboard.setData(rtf, forType: .rtf)
        }
    }

    /// Stand-in for what RTF can't carry: a line of U+2500 (glyphs connect
    /// edge-to-edge); 40 chars reads full-width yet never wraps in ~72-char columns.
    static func rtfFallbackBody(_ body: String) -> String {
        body.replacingOccurrences(of: "<hr>", with: "<p>\(rtfRuleStandIn)</p>")
    }

    /// The visible horizontal-rule stand-in for the RTF flavor.
    static let rtfRuleStandIn = String(repeating: "─", count: 40)

    /// Rich targets show task items as plain bullets: drop the GFM checkbox
    /// inputs the renderer emits (the .html flavor keeps them).
    static func stripTaskCheckboxes(_ body: String) -> String {
        body
            .replacingOccurrences(of: "<input type=\"checkbox\" checked disabled> ", with: "")
            .replacingOccurrences(of: "<input type=\"checkbox\" disabled> ", with: "")
    }

    /// A minimal Safari-style web archive with `html` as its main resource.
    static func webArchiveData(html: String) -> Data? {
        let resource: [String: Any] = [
            "WebResourceData": Data(html.utf8),
            "WebResourceMIMEType": "text/html",
            "WebResourceTextEncodingName": "UTF-8",
            "WebResourceURL": "about:blank",
        ]
        return try? PropertyListSerialization.data(
            fromPropertyList: ["WebMainResource": resource],
            format: .binary,
            options: 0
        )
    }

    // MARK: - Pure-AppKit AST → RTF Attributed String

    private struct RTFEnv {
        let registry: ExtensionRegistry
        let extensionsByID: [String: any MarkdownExtension]
        let directivesByID: [String: any MarkdownDirective]
        let directiveSettings: DirectiveRegistrySettings
        let bodyFont: NSFont
        let codeFont: NSFont
        let codeBackground: NSColor
        let theme: MarkdownEditorTheme

        func directive(forNodeID nodeID: String) -> (any MarkdownDirective)? {
            DirectiveRegistry.directiveID(forNodeID: nodeID).flatMap { directivesByID[$0] }
        }
    }

    /// Builds a clean `NSAttributedString` directly from `DocumentAST` using
    /// pure AppKit primitives (no WebKit HTML parsing).
    @MainActor
    static func rtfAttributedString(
        from markdown: String,
        extensions: [any MarkdownExtension] = [],
        directives: [any MarkdownDirective] = [],
        directiveSettings: DirectiveRegistrySettings = .default
    ) -> NSAttributedString {
        let ns = markdown as NSString
        let directiveRegistry = DirectiveRegistry(directives: directives, settings: directiveSettings)
        let registry = ExtensionRegistry(extensions: extensions, directives: directiveRegistry)
        var extensionsByID: [String: any MarkdownExtension] = [:]
        for ext in extensions { extensionsByID[ext.id] = ext }
        var directivesByID: [String: any MarkdownDirective] = [:]
        for directive in directives { directivesByID[directive.id] = directive }

        let baseSize: CGFloat = 14
        let env = RTFEnv(
            registry: registry,
            extensionsByID: extensionsByID,
            directivesByID: directivesByID,
            directiveSettings: directiveSettings,
            bodyFont: NSFont.systemFont(ofSize: baseSize),
            codeFont: NSFont.monospacedSystemFont(ofSize: baseSize - 1, weight: .regular),
            codeBackground: NSColor(srgbRed: 0.5, green: 0.5, blue: 0.5, alpha: 0.14),
            theme: .default
        )

        let blocks = DocumentAST.parse(markdown, registry: registry)
        let output = NSMutableAttributedString()
        for block in blocks {
            guard let rendered = renderRTFBlock(block, ns: ns, env: env), rendered.length > 0 else { continue }
            if output.length > 0 {
                output.append(NSAttributedString(string: "\n"))
            }
            output.append(rendered)
        }
        return output
    }

    @MainActor
    private static func renderRTFBlock(_ block: BlockNode, ns: NSString, env: RTFEnv) -> NSAttributedString? {
        switch block {
        case .blank:
            return nil

        case .heading(let level, _, _, let inlines):
            let clamped = min(max(level, 1), 6)
            let size = max(12, round(env.bodyFont.pointSize * HeadingStyle.default.fontMultiplier(for: clamped)))
            let font = NSFont.boldSystemFont(ofSize: size)
            let para = makeParagraphStyle(spacingBefore: 8, spacingAfter: 6)
            let out = NSMutableAttributedString()
            appendRTFInlines(inlines, ns: ns, env: env, font: font, linkable: true, into: out)
            applyParagraphStyle(para, to: out)
            return out

        case .paragraph(_, let inlines):
            let para = makeParagraphStyle(spacingAfter: 8)
            let out = NSMutableAttributedString()
            appendRTFInlines(inlines, ns: ns, env: env, font: env.bodyFont, linkable: true, into: out)
            trimTrailingNewlines(out)
            guard out.length > 0 else { return nil }
            applyParagraphStyle(para, to: out)
            return out

        case .blockquote(let range, _):
            let raw = ns.substring(with: range)
            let stripped = raw
                .components(separatedBy: "\n")
                .map(MarkdownHTMLRenderer.stripQuoteMarkers)
                .filter { !$0.isEmpty }
                .joined(separator: "\n")
            guard !stripped.isEmpty else { return nil }
            let inlines = InlineParser.parse(stripped, registry: env.registry)
            let para = makeParagraphStyle(spacingAfter: 8, firstLineHeadIndent: 16, headIndent: 16)
            let out = NSMutableAttributedString()
            appendRTFInlines(inlines, ns: stripped as NSString, env: env, font: env.bodyFont, linkable: true, into: out)
            let full = NSRange(location: 0, length: out.length)
            if full.length > 0 {
                out.addAttribute(.foregroundColor, value: NSColor.secondaryLabelColor, range: full)
                out.addAttribute(.paragraphStyle, value: para, range: full)
            }
            return out

        case .list(_, let items):
            return renderRTFList(items: items, ns: ns, env: env)

        case .codeBlock(let range):
            let body = codeBlockBody(range: range, ns: ns)
            let para = makeParagraphStyle(spacingAfter: 8, firstLineHeadIndent: 12, headIndent: 12)
            return NSAttributedString(string: body, attributes: [
                .font: env.codeFont,
                .backgroundColor: env.codeBackground,
                .paragraphStyle: para,
            ])

        case .blockLatex(let range):
            let body = ns.substring(with: range).trimmingCharacters(in: .newlines)
            let para = makeParagraphStyle(spacingAfter: 8)
            return NSAttributedString(string: body, attributes: [
                .font: env.codeFont,
                .paragraphStyle: para,
            ])

        case .table(let range):
            return renderRTFTable(range: range, ns: ns, env: env)

        case .thematicBreak:
            let para = makeParagraphStyle(spacingAfter: 8)
            return NSAttributedString(string: Self.rtfRuleStandIn, attributes: [
                .font: env.bodyFont,
                .foregroundColor: NSColor.secondaryLabelColor,
                .paragraphStyle: para,
            ])

        case .ext(let node):
            let para = makeParagraphStyle(spacingAfter: 8)
            let out = NSMutableAttributedString()
            guard let ext = env.extensionsByID[node.extensionID] else {
                let raw = ns.substring(with: node.range).trimmingCharacters(in: .newlines)
                return NSAttributedString(string: raw, attributes: [.font: env.bodyFont, .paragraphStyle: para])
            }
            appendRTFInlines(node.inlines, ns: ns, env: env, font: env.bodyFont, linkable: true, into: out)
            trimTrailingNewlines(out)
            let full = NSRange(location: 0, length: out.length)
            if full.length > 0 {
                let extAttrs = rtfSafeAttributes(ext.contentAttributes(theme: env.theme))
                if !extAttrs.isEmpty {
                    out.addAttributes(extAttrs, range: full)
                }
                out.addAttribute(.paragraphStyle, value: para, range: full)
            }
            return out
        }
    }

    @MainActor
    private static func renderRTFList(items: [ListItem], ns: NSString, env: RTFEnv) -> NSAttributedString? {
        guard !items.isEmpty else { return nil }
        let out = NSMutableAttributedString()
        var indentStack: [(indent: Int, ordered: Bool, count: OrderedListCount)] = []

        for (idx, item) in items.enumerated() {
            while let top = indentStack.last, top.indent > item.indent {
                indentStack.removeLast()
            }
            if let top = indentStack.last, top.indent == item.indent {
                if top.ordered != item.ordered {
                    indentStack[indentStack.count - 1] = (item.indent, item.ordered, OrderedListCount())
                }
            } else {
                indentStack.append((item.indent, item.ordered, OrderedListCount()))
            }

            let depth = max(0, indentStack.count - 1)
            let prefix: String
            if item.ordered {
                let shown = indentStack[depth].count.next(item.number ?? 1)
                prefix = "\(shown). "
            } else {
                // Rich targets present task items as plain bullets, matching rich HTML.
                prefix = "• "
            }

            if idx > 0 {
                out.append(NSAttributedString(string: "\n"))
            }
            let lineStart = out.length
            out.append(NSAttributedString(string: prefix, attributes: [.font: env.bodyFont]))
            appendRTFInlines(item.inlines, ns: ns, env: env, font: env.bodyFont, linkable: true, into: out)
            let lineRange = NSRange(location: lineStart, length: out.length - lineStart)
            let isLast = idx == items.count - 1
            let para = makeParagraphStyle(
                spacingAfter: isLast ? 8 : 3,
                firstLineHeadIndent: CGFloat(depth) * 18,
                headIndent: CGFloat(depth + 1) * 18
            )
            if lineRange.length > 0 {
                out.addAttribute(.paragraphStyle, value: para, range: lineRange)
            }
        }
        return out
    }

    @MainActor
    private static func renderRTFTable(range: NSRange, ns: NSString, env: RTFEnv) -> NSAttributedString {
        let raw = ns.substring(with: range)
        guard let parsed = MarkdownStyler.parseTableSource(raw) else {
            let para = makeParagraphStyle(spacingAfter: 8)
            return NSAttributedString(
                string: raw.trimmingCharacters(in: .newlines),
                attributes: [.font: env.codeFont, .paragraphStyle: para]
            )
        }
        let headerFont = composeEmphasis(env.bodyFont, kind: .bold)
        let out = NSMutableAttributedString()

        func appendRow(_ cells: [String], font: NSFont, spacingAfter: CGFloat) {
            if out.length > 0 {
                out.append(NSAttributedString(string: "\n"))
            }
            let rowStart = out.length
            for (col, cell) in cells.enumerated() {
                if col > 0 {
                    out.append(NSAttributedString(string: " | ", attributes: [.font: font]))
                }
                let normalized = MarkdownStyler.expandCellLineBreaks(cell)
                    .replacingOccurrences(of: "\n", with: " ")
                let cellInlines = InlineParser.parse(normalized, registry: env.registry)
                appendRTFInlines(cellInlines, ns: normalized as NSString, env: env, font: font, linkable: true, into: out)
            }
            let rowRange = NSRange(location: rowStart, length: out.length - rowStart)
            if rowRange.length > 0 {
                out.addAttribute(.paragraphStyle, value: makeParagraphStyle(spacingAfter: spacingAfter), range: rowRange)
            }
        }

        appendRow(parsed.header, font: headerFont, spacingAfter: parsed.rows.isEmpty ? 8 : 4)
        for (idx, row) in parsed.rows.enumerated() {
            appendRow(row, font: env.bodyFont, spacingAfter: idx == parsed.rows.count - 1 ? 8 : 4)
        }
        return out
    }

    @MainActor
    private static func appendRTFInlines(
        _ nodes: [InlineNode],
        ns: NSString,
        env: RTFEnv,
        font: NSFont,
        linkable: Bool,
        into out: NSMutableAttributedString
    ) {
        for node in nodes {
            switch node {
            case .text(let r):
                let s = ns.substring(with: r)
                appendPlainWithSafeAutolinks(s, font: font, linkable: linkable, into: out)

            case .escape(_, let character, _):
                out.append(NSAttributedString(string: ns.substring(with: character), attributes: [.font: font]))

            case .code(_, let content):
                let inlineCodeFont = NSFont.monospacedSystemFont(ofSize: max(11, round(font.pointSize * 0.9)), weight: .regular)
                out.append(NSAttributedString(string: ns.substring(with: content), attributes: [
                    .font: inlineCodeFont,
                    .backgroundColor: env.codeBackground,
                ]))

            case .emphasis(let kind, _, _, let children):
                let childFont = composeEmphasis(font, kind: kind)
                appendRTFInlines(children, ns: ns, env: env, font: childFont, linkable: linkable, into: out)

            case .link(_, _, let urlRange, _, let children):
                let start = out.length
                appendRTFInlines(children, ns: ns, env: env, font: font, linkable: false, into: out)
                let span = NSRange(location: start, length: out.length - start)
                if span.length > 0,
                   let safeURL = MarkdownHTMLRenderer.sanitizedLinkURL(ns.substring(with: urlRange)),
                   let url = URL(string: safeURL) {
                    out.addAttribute(.link, value: url, range: span)
                }

            case .image(_, let alt, _, _):
                // Never fetch or embed remote/local image resources in RTF copy.
                out.append(NSAttributedString(string: ns.substring(with: alt), attributes: [.font: font]))

            case .wikiLink(_, let name, _, _):
                out.append(NSAttributedString(string: ns.substring(with: name), attributes: [.font: font]))

            case .imageEmbed(_, let target, _):
                out.append(NSAttributedString(string: ns.substring(with: target), attributes: [.font: font]))

            case .inlineLatex(let range, _, _):
                out.append(NSAttributedString(string: ns.substring(with: range), attributes: [.font: font]))

            case .ext(let extNode):
                appendRTFExtension(extNode, ns: ns, env: env, font: font, linkable: linkable, into: out)
            }
        }
    }

    @MainActor
    private static func appendRTFExtension(
        _ node: ExtensionInlineNode,
        ns: NSString,
        env: RTFEnv,
        font: NSFont,
        linkable: Bool,
        into out: NSMutableAttributedString
    ) {
        if let directive = env.directive(forNodeID: node.extensionID) {
            let marker = directive.syntax.marker ?? env.directiveSettings.defaultMarker
            let context = DirectiveContext(
                theme: env.theme,
                inheritedFont: font,
                isActive: false,
                marker: marker
            )
            let prefix = node.markers.first ?? node.range
            let arguments = DirectiveArguments(
                parsing: DirectiveScanner.argumentsRange(inPrefix: prefix, of: ns),
                in: ns,
                schema: directive.syntax.parameters
            )
            if node.markers.isEmpty {
                switch directive.presentation(arguments: arguments, context: context) {
                case .text(let replacement):
                    out.append(NSAttributedString(string: replacement, attributes: [.font: font]))
                default:
                    out.append(NSAttributedString(string: ns.substring(with: node.range), attributes: [.font: font]))
                }
                return
            }
            let style = directive.style(arguments: arguments, context: context)
            let bodyFont = style.font.apply(to: font)
            let start = out.length
            if node.children.isEmpty {
                out.append(NSAttributedString(string: ns.substring(with: node.contentRange), attributes: [.font: bodyFont]))
            } else {
                appendRTFInlines(node.children, ns: ns, env: env, font: bodyFont, linkable: linkable, into: out)
            }
            let span = NSRange(location: start, length: out.length - start)
            let safeAttrs = rtfSafeAttributes(style.attributes)
            if span.length > 0, !safeAttrs.isEmpty {
                out.addAttributes(safeAttrs, range: span)
            }
            return
        }

        guard let ext = env.extensionsByID[node.extensionID] else {
            out.append(NSAttributedString(string: ns.substring(with: node.range), attributes: [.font: font]))
            return
        }
        let start = out.length
        if node.children.isEmpty {
            out.append(NSAttributedString(string: ns.substring(with: node.contentRange), attributes: [.font: font]))
        } else {
            appendRTFInlines(node.children, ns: ns, env: env, font: font, linkable: linkable, into: out)
        }
        let span = NSRange(location: start, length: out.length - start)
        if span.length > 0 {
            let safeAttrs = rtfSafeAttributes(ext.contentAttributes(theme: env.theme))
            if !safeAttrs.isEmpty {
                out.addAttributes(safeAttrs, range: span)
            }
        }
    }

    private static func appendPlainWithSafeAutolinks(
        _ s: String,
        font: NSFont,
        linkable: Bool,
        into out: NSMutableAttributedString
    ) {
        guard !s.isEmpty else { return }
        guard linkable else {
            out.append(NSAttributedString(string: s, attributes: [.font: font]))
            return
        }
        let matches = MarkdownHTMLRenderer.safeAutolinkMatches(in: s)
        guard !matches.isEmpty else {
            out.append(NSAttributedString(string: s, attributes: [.font: font]))
            return
        }
        let ns = s as NSString
        var cursor = 0
        for match in matches {
            if match.range.location > cursor {
                let prefix = ns.substring(with: NSRange(location: cursor, length: match.range.location - cursor))
                out.append(NSAttributedString(string: prefix, attributes: [.font: font]))
            }
            let display = ns.substring(with: match.range)
            var attrs: [NSAttributedString.Key: Any] = [.font: font]
            if let url = URL(string: match.url) {
                attrs[.link] = url
            }
            out.append(NSAttributedString(string: display, attributes: attrs))
            cursor = NSMaxRange(match.range)
        }
        if cursor < ns.length {
            out.append(NSAttributedString(string: ns.substring(from: cursor), attributes: [.font: font]))
        }
    }

    private static func composeEmphasis(_ current: NSFont, kind: EmphasisKind) -> NSFont {
        var traits = current.fontDescriptor.symbolicTraits.intersection([.bold, .italic])
        switch kind {
        case .bold: traits.insert(.bold)
        case .italic: traits.insert(.italic)
        case .boldItalic: traits.formUnion([.bold, .italic])
        }
        return NSFont(descriptor: current.fontDescriptor.withSymbolicTraits(traits), size: current.pointSize) ?? current
    }

    private static func rtfSafeAttributes(_ raw: [NSAttributedString.Key: Any]) -> [NSAttributedString.Key: Any] {
        var attrs = raw
        if let fill = attrs.removeValue(forKey: .markdownBlockBackground) {
            attrs[.backgroundColor] = fill
        }
        return attrs
    }

    private static func codeBlockBody(range: NSRange, ns: NSString) -> String {
        let raw = ns.substring(with: range)
        var lines = raw.components(separatedBy: "\n")
        if lines.last == "" { lines.removeLast() }
        var body = Array(lines.dropFirst())
        if let last = body.last, last.hasPrefix("```") { body.removeLast() }
        return body.joined(separator: "\n")
    }

    private static func makeParagraphStyle(
        spacingBefore: CGFloat = 0,
        spacingAfter: CGFloat = 0,
        firstLineHeadIndent: CGFloat = 0,
        headIndent: CGFloat = 0
    ) -> NSParagraphStyle {
        let style = NSMutableParagraphStyle()
        style.paragraphSpacingBefore = spacingBefore
        style.paragraphSpacing = spacingAfter
        style.firstLineHeadIndent = firstLineHeadIndent
        style.headIndent = headIndent
        return style
    }

    private static func applyParagraphStyle(_ style: NSParagraphStyle, to text: NSMutableAttributedString) {
        guard text.length > 0 else { return }
        text.addAttribute(.paragraphStyle, value: style, range: NSRange(location: 0, length: text.length))
    }

    private static func trimTrailingNewlines(_ text: NSMutableAttributedString) {
        let s = text.mutableString
        while s.length > 0 {
            let c = s.character(at: s.length - 1)
            if c == 0x0A || c == 0x0D {
                text.deleteCharacters(in: NSRange(location: s.length - 1, length: 1))
            } else {
                break
            }
        }
    }
}
