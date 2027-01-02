import AppKit
import SwiftUI

/// Lightweight native Markdown block renderer for Inbox reader & Report previews.
/// Supports standalone & inline `[[task:<uuid>]]` / `[[inbox:<uuid>]]` entity chips,
/// H1–H6 headings, CommonMark ```` ``` ```` / `~~~` code fences, inline & standalone images,
/// remote `https://` images, Vital rehosted `/api/v1/uploads/<uuid>` images, and strict link sanitization.
struct MarkdownDocumentView: View {
    let markdown: String
    var fontSize: CGFloat = 14.5
    var embeds: ReportEmbeds? = nil
    var assets: [InboxAsset]? = nil
    var resolveEntity: ((String, String) -> (title: String, isDone: Bool)?)? = nil
    var resolveUploadURL: ((String) async -> URL?)? = nil
    var onOpenEntity: ((String, String) -> Void)? = nil
    var onOpenVitalURL: ((String) -> Void)? = nil

    @State private var blockMemo = BlockMemo()

    struct Block: Identifiable {
        enum Kind {
            case heading(Int, AttributedString)
            case quote(AttributedString)
            case bullet(AttributedString)
            case ordered(String, AttributedString)
            case checklist(Bool, AttributedString)
            case table(headers: [AttributedString], rows: [[AttributedString]])
            case code(String)
            case image(alt: String, url: String?, attachmentId: String?, linkURL: String? = nil)
            case entity(kind: String, id: String)
            case paragraph(AttributedString)
            case divider
        }
        let id: Int
        let kind: Kind
    }

    private static let linkedImageLineRegex = try? NSRegularExpression(
        pattern: #"^\[!\[([^\]]*)\]\(((?:https?://|/api/v1/uploads/)[^)\s]+)(?:\s+"[^"]*")?\)\]\(((?:[^\s()]+|\([^\s()]*\))+)(?:\s+"[^"]*")?\)$"#,
        options: []
    )

    private static let imageLineRegex = try? NSRegularExpression(
        pattern: #"^!\[([^\]]*)\]\(((?:https?://|/api/v1/uploads/)[^)\s]+)(?:\s+"[^"]*")?\)$"#,
        options: []
    )

    /// Matches linked images `[![alt](imgURL)](linkURL)` BEFORE bare inline images `![alt](imgURL)`
    /// so linked badges/screenshots become clickable image blocks instead of broken `[` + image + `](...)`.
    private static let inlineImageRegex = try? NSRegularExpression(
        pattern: #"\[!\[([^\]]*)\]\(((?:https?://|/api/v1/uploads/)[^)\s]+)(?:\s+"[^"]*")?\)\]\(((?:[^\s()]+|\([^\s()]*\))+)(?:\s+"[^"]*")?\)|!\[([^\]]*)\]\(((?:https?://|/api/v1/uploads/)[^)\s]+)(?:\s+"[^"]*")?\)"#,
        options: []
    )

    private static let orderedLineRegex = try? NSRegularExpression(
        pattern: #"^(\d+)\.\s+(.*)$"#,
        options: []
    )

    private static let checklistLineRegex = try? NSRegularExpression(
        pattern: #"^[-*+]\s+\[([ xX])\]\s+(.*)$"#,
        options: []
    )

    private final class ParsedBlocksBox: NSObject {
        let blocks: [Block]
        init(_ blocks: [Block]) { self.blocks = blocks }
    }

    /// O(1) sampled-hash cache key avoiding full-document `Data` copies and SHA-256 on every render.
    /// Both `hash` and `isEqual` operate strictly on raw UTF-8 bytes so the `NSObject` contract holds
    /// even for canonically equivalent NFC vs NFD strings.
    private final class MarkdownCacheKey: NSObject, @unchecked Sendable {
        let text: String
        private let cachedHash: Int

        init(_ text: String) {
            self.text = text
            self.cachedHash = Self.sampleHash(text)
        }

        private static func sampleHash(_ text: String) -> Int {
            var hasher = Hasher()
            let utf8 = text.utf8
            let count = utf8.count
            hasher.combine(count)
            if count <= 192 {
                let hashedContiguous: Bool = utf8.withContiguousStorageIfAvailable { buf in
                    for i in 0..<buf.count { hasher.combine(buf[i]) }
                    return true
                } ?? false
                if !hashedContiguous {
                    for b in utf8 { hasher.combine(b) }
                }
            } else {
                let hashedContiguous: Bool = utf8.withContiguousStorageIfAvailable { buf in
                    let n = buf.count
                    for i in 0..<64 { hasher.combine(buf[i]) }
                    let midStart = (n - 64) / 2
                    for i in midStart..<(midStart + 64) { hasher.combine(buf[i]) }
                    for i in (n - 64)..<n { hasher.combine(buf[i]) }
                    return true
                } ?? false
                if !hashedContiguous {
                    let headEnd = utf8.index(utf8.startIndex, offsetBy: 64)
                    let midStart = utf8.index(utf8.startIndex, offsetBy: (count - 64) / 2)
                    let midEnd = utf8.index(midStart, offsetBy: 64)
                    let tailStart = utf8.index(utf8.endIndex, offsetBy: -64)
                    for b in utf8[utf8.startIndex..<headEnd] { hasher.combine(b) }
                    for b in utf8[midStart..<midEnd] { hasher.combine(b) }
                    for b in utf8[tailStart..<utf8.endIndex] { hasher.combine(b) }
                }
            }
            return hasher.finalize()
        }

        override var hash: Int { cachedHash }

        override func isEqual(_ object: Any?) -> Bool {
            guard let other = object as? MarkdownCacheKey else { return false }
            if self === other { return true }
            guard cachedHash == other.cachedHash else { return false }
            let fastResult: Bool? = text.utf8.withContiguousStorageIfAvailable { bufA -> Bool? in
                other.text.utf8.withContiguousStorageIfAvailable { bufB -> Bool in
                    guard bufA.count == bufB.count else { return false }
                    if bufA.count == 0 || bufA.baseAddress == bufB.baseAddress { return true }
                    guard let ptrA = bufA.baseAddress, let ptrB = bufB.baseAddress else { return false }
                    return memcmp(ptrA, ptrB, bufA.count) == 0
                }
            } ?? nil
            if let fastResult { return fastResult }
            return text.utf8.elementsEqual(other.text.utf8)
        }
    }

    /// Per-view L1 memo so repeated `body` evaluations with the same String skip even `NSCache` locking.
    @MainActor
    private final class BlockMemo {
        private var hasValue = false
        private var generation: UInt64 = 0
        private var lastMarkdown: String = ""
        private var lastBlocks: [Block] = []

        func blocks(for markdown: String) -> [Block] {
            let currentGen = MarkdownDocumentView.cacheGeneration
            if hasValue && generation == currentGen && lastMarkdown == markdown {
                return lastBlocks
            }
            let resolved = MarkdownDocumentView.cachedBlocks(for: markdown)
            hasValue = true
            generation = currentGen
            lastMarkdown = markdown
            lastBlocks = resolved
            return resolved
        }
    }

    private static let maxCachedMarkdownBytes = 2 * 1024 * 1024

    @MainActor
    private static var cacheGeneration: UInt64 = 0

    @MainActor
    private static let blockCache: NSCache<MarkdownCacheKey, ParsedBlocksBox> = {
        let c = NSCache<MarkdownCacheKey, ParsedBlocksBox>()
        c.countLimit = 40
        c.totalCostLimit = 16 * 1024 * 1024
        return c
    }()

    @MainActor
    private(set) static var parseCountForTesting: Int = 0

    @MainActor
    static func clearCache() {
        cacheGeneration &+= 1
        blockCache.removeAllObjects()
    }

    @MainActor
    static func cachedBlockCountForTesting(for markdown: String) -> Int {
        cachedBlocks(for: markdown).count
    }

    static func parseBlocksForTesting(from markdown: String) -> [Block] {
        parseBlocks(from: markdown)
    }

    private static func sanitizedImageLinkURL(_ raw: String) -> String? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              let url = URL(string: trimmed),
              isAllowedMarkdownLink(url) else {
            return nil
        }
        return trimmed
    }

    /// Lightweight CommonMark-aware tracker for unclosed inline emphasis spans (`**`, `*`, `__`, `_`, `~~`)
    /// so inline images inside an open emphasis span never split delimiters across separate `Text` blocks.
    private struct EmphasisDelimiterTracker {
        private var boldStar = false
        private var italicStar = false
        private var boldUnderscore = false
        private var italicUnderscore = false
        private var strikethrough = false
        private var lastChar: Character? = nil

        var hasOpenEmphasis: Bool {
            boldStar || italicStar || boldUnderscore || italicUnderscore || strikethrough
        }

        mutating func reset() {
            boldStar = false
            italicStar = false
            boldUnderscore = false
            italicUnderscore = false
            strikethrough = false
            lastChar = nil
        }

        mutating func recordOpaqueToken(endingWith char: Character = ")") {
            lastChar = char
        }

        mutating func consume(_ text: String, followedBy nextTokenFirstChar: Character? = nil) {
            let chars = Array(text)
            let count = chars.count
            guard count > 0 else { return }
            var i = 0
            while i < count {
                let ch = chars[i]
                if ch == "\\" {
                    i += 2
                    continue
                }
                if ch == "*" || ch == "_" || ch == "~" {
                    var end = i
                    while end < count && chars[end] == ch { end += 1 }
                    let runLen = end - i
                    let prev: Character? = i > 0 ? chars[i - 1] : lastChar
                    let next: Character? = end < count ? chars[end] : nextTokenFirstChar
                    let prevIsSpace = prev == nil || prev!.isWhitespace || prev!.isNewline
                    let nextIsSpace = next == nil || next!.isWhitespace || next!.isNewline

                    if ch == "*" {
                        let canOpen = !nextIsSpace
                        let canClose = !prevIsSpace
                        if canOpen || canClose {
                            if (runLen / 2) % 2 == 1 {
                                Self.toggle(&boldStar, canOpen: canOpen, canClose: canClose)
                            }
                            if runLen % 2 == 1 {
                                Self.toggle(&italicStar, canOpen: canOpen, canClose: canClose)
                            }
                        }
                    } else if ch == "_" {
                        let prevAlnum = prev.map { $0.isLetter || $0.isNumber } ?? false
                        let nextAlnum = next.map { $0.isLetter || $0.isNumber } ?? false
                        let canOpen = !nextIsSpace && !prevAlnum
                        let canClose = !prevIsSpace && !nextAlnum
                        if canOpen || canClose {
                            if (runLen / 2) % 2 == 1 {
                                Self.toggle(&boldUnderscore, canOpen: canOpen, canClose: canClose)
                            }
                            if runLen % 2 == 1 {
                                Self.toggle(&italicUnderscore, canOpen: canOpen, canClose: canClose)
                            }
                        }
                    } else if ch == "~", runLen == 2 {
                        let canOpen = !nextIsSpace
                        let canClose = !prevIsSpace
                        if canOpen || canClose {
                            Self.toggle(&strikethrough, canOpen: canOpen, canClose: canClose)
                        }
                    }
                    i = end
                    continue
                }
                i += 1
            }
            lastChar = chars.last
        }

        private static func toggle(_ flag: inout Bool, canOpen: Bool, canClose: Bool) {
            if flag {
                if canClose { flag = false }
            } else {
                if canOpen { flag = true }
            }
        }
    }

    /// Whitelists safe URL targets for rendered Markdown links: `http://`, `https://`, `mailto:`,
    /// `vital://`, and relative `/api/v1/uploads/<uuid>`. Strips all other schemes (`file://`,
    /// `smb://`, `javascript:`, `shortcuts://`, `ssh://`, etc.).
    static func isAllowedMarkdownLink(_ url: URL) -> Bool {
        let raw = url.absoluteString
        if let scheme = url.scheme?.lowercased() {
            switch scheme {
            case "http", "https", "mailto":
                return VitalProtocol.externalSafeURL(raw) != nil
            case "vital":
                return VitalProtocol.routePath(fromVitalURLString: raw) != nil
            default:
                return false
            }
        }
        guard (url.host ?? "").isEmpty else { return false }
        return VitalEntitySyntax.uploadId(from: raw) != nil
    }

    static func parseInline(_ raw: String) -> AttributedString {
        guard let attr = try? AttributedString(
            markdown: raw,
            options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)
        ) else {
            return AttributedString(raw)
        }
        var sanitized = attr
        let disallowedRanges: [Range<AttributedString.Index>] = sanitized.runs.compactMap { run in
            guard let link = run[AttributeScopes.FoundationAttributes.LinkAttribute.self] else { return nil }
            return isAllowedMarkdownLink(link) ? nil : run.range
        }
        for range in disallowedRanges {
            sanitized[range][AttributeScopes.FoundationAttributes.LinkAttribute.self] = nil
        }
        return sanitized
    }

    @MainActor
    private static func cachedBlocks(for markdown: String) -> [Block] {
        let byteCount = markdown.utf8.count
        if byteCount > maxCachedMarkdownBytes {
            parseCountForTesting += 1
            return parseBlocks(from: markdown)
        }
        let key = MarkdownCacheKey(markdown)
        if let hit = blockCache.object(forKey: key) {
            return hit.blocks
        }
        let parsed = parseBlocks(from: markdown)
        parseCountForTesting += 1
        let cost = max(256, byteCount * 6)
        blockCache.setObject(ParsedBlocksBox(parsed), forKey: key, cost: cost)
        return parsed
    }

    private static func splitTableRow(_ line: String) -> [String] {
        var s = line.trimmingCharacters(in: .whitespaces)
        if s.hasPrefix("|") { s.removeFirst() }
        if s.hasSuffix("|") { s.removeLast() }
        return s.split(separator: "|", omittingEmptySubsequences: false)
            .map { $0.trimmingCharacters(in: .whitespaces) }
    }

    private static func isTableSeparator(_ line: String) -> Bool {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        guard trimmed.contains("|"), trimmed.contains("-") else { return false }
        let allowed = CharacterSet(charactersIn: "|-: ")
        return trimmed.unicodeScalars.allSatisfy { allowed.contains($0) }
    }

    private static func parseHeadingLine(_ trimmed: String) -> (level: Int, content: String)? {
        var level = 0
        var idx = trimmed.startIndex
        while idx < trimmed.endIndex && trimmed[idx] == "#" && level < 6 {
            level += 1
            idx = trimmed.index(after: idx)
        }
        guard level >= 1, idx < trimmed.endIndex, trimmed[idx] == " " || trimmed[idx] == "\t" else {
            return nil
        }
        let rest = String(trimmed[trimmed.index(after: idx)...]).trimmingCharacters(in: .whitespaces)
        return (level, rest)
    }

    private static func matchOrderedLine(_ line: String) -> (String, String)? {
        guard let re = orderedLineRegex else { return nil }
        let ns = line as NSString
        guard let m = re.firstMatch(in: line, range: NSRange(location: 0, length: ns.length)),
              m.numberOfRanges == 3 else { return nil }
        return (ns.substring(with: m.range(at: 1)), ns.substring(with: m.range(at: 2)))
    }

    static func parseChecklistLine(_ line: String) -> (checked: Bool, content: String)? {
        guard let re = checklistLineRegex else { return nil }
        let ns = line as NSString
        guard let m = re.firstMatch(in: line, range: NSRange(location: 0, length: ns.length)),
              m.numberOfRanges == 3 else { return nil }
        let marker = ns.substring(with: m.range(at: 1))
        let content = ns.substring(with: m.range(at: 2))
        return (checked: marker == "x" || marker == "X", content: content)
    }

    private static func parseBlocks(from markdown: String) -> [Block] {
        let lines = markdown.replacingOccurrences(of: "\r\n", with: "\n").split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        var result: [Block] = []
        var idx = 0
        var blockId = 0

        func appendInlineEntities(in text: String) {
            for ref in VitalEntitySyntax.extractEntityRefs(from: text) {
                result.append(Block(id: blockId, kind: .entity(kind: ref.kind, id: ref.id)))
                blockId += 1
            }
        }

        func appendParagraphSegments(from cleaned: String) {
            guard !cleaned.isEmpty else { return }
            guard cleaned.contains("!["), let re = inlineImageRegex else {
                result.append(Block(id: blockId, kind: .paragraph(parseInline(cleaned))))
                blockId += 1
                return
            }

            var pendingText = ""
            var emphasis = EmphasisDelimiterTracker()
            func flushPendingText() {
                let trimmedText = pendingText.trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmedText.isEmpty {
                    result.append(Block(id: blockId, kind: .paragraph(parseInline(trimmedText))))
                    blockId += 1
                }
                pendingText = ""
                emphasis.reset()
            }

            for seg in VitalEntitySyntax.splitCodeAndText(in: cleaned) {
                switch seg {
                case .code(let codeStr):
                    pendingText.append(codeStr)
                    emphasis.recordOpaqueToken(endingWith: "`")
                case .text(let plain):
                    guard plain.contains("![") else {
                        pendingText.append(plain)
                        emphasis.consume(plain)
                        continue
                    }
                    let ns = plain as NSString
                    let matches = re.matches(in: plain, range: NSRange(location: 0, length: ns.length))
                    guard !matches.isEmpty else {
                        pendingText.append(plain)
                        emphasis.consume(plain)
                        continue
                    }
                    var cursor = 0
                    for match in matches where match.numberOfRanges == 6 {
                        let matchRange = match.range
                        let matchStartChar: Character = (match.range(at: 2).location != NSNotFound) ? "[" : "!"
                        if matchRange.location > cursor {
                            let prefixChunk = ns.substring(with: NSRange(location: cursor, length: matchRange.location - cursor))
                            pendingText.append(prefixChunk)
                            emphasis.consume(prefixChunk, followedBy: matchStartChar)
                        }
                        if emphasis.hasOpenEmphasis {
                            // Keep images nested inside an open emphasis span in the same Text block
                            // so closing delimiters (`**`, `*`, `_`, `~~`) are never orphaned as literal text.
                            pendingText.append(ns.substring(with: matchRange))
                            emphasis.recordOpaqueToken(endingWith: ")")
                            cursor = matchRange.location + matchRange.length
                            continue
                        }
                        flushPendingText()
                        let alt: String
                        let rawURL: String
                        let safeLinkURL: String?
                        if match.range(at: 2).location != NSNotFound && match.range(at: 3).location != NSNotFound {
                            alt = ns.substring(with: match.range(at: 1))
                            rawURL = ns.substring(with: match.range(at: 2))
                            safeLinkURL = sanitizedImageLinkURL(ns.substring(with: match.range(at: 3)))
                        } else if match.range(at: 5).location != NSNotFound {
                            alt = ns.substring(with: match.range(at: 4))
                            rawURL = ns.substring(with: match.range(at: 5))
                            safeLinkURL = nil
                        } else {
                            pendingText.append(ns.substring(with: matchRange))
                            cursor = matchRange.location + matchRange.length
                            continue
                        }
                        let attId = VitalEntitySyntax.uploadId(from: rawURL)
                        result.append(Block(id: blockId, kind: .image(alt: alt, url: attId == nil ? rawURL : nil, attachmentId: attId, linkURL: safeLinkURL)))
                        blockId += 1
                        cursor = matchRange.location + matchRange.length
                    }
                    if cursor < ns.length {
                        let tailChunk = ns.substring(from: cursor)
                        pendingText.append(tailChunk)
                        emphasis.consume(tailChunk)
                    }
                }
            }
            flushPendingText()
        }

        while idx < lines.count {
            let line = lines[idx]
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty {
                idx += 1
                continue
            }
            if let fence = VitalEntitySyntax.parseOpeningFence(line) {
                idx += 1
                var codeLines: [String] = []
                while idx < lines.count && !VitalEntitySyntax.isClosingFence(lines[idx], char: fence.char, minLength: fence.length) {
                    codeLines.append(lines[idx])
                    idx += 1
                }
                if idx < lines.count { idx += 1 }
                result.append(Block(id: blockId, kind: .code(codeLines.joined(separator: "\n"))))
                blockId += 1
                continue
            }
            if trimmed == "---" || trimmed == "***" {
                result.append(Block(id: blockId, kind: .divider))
                blockId += 1
                idx += 1
                continue
            }
            // Markdown pipe table (header + separator + data rows)
            if trimmed.contains("|"), idx + 1 < lines.count, isTableSeparator(lines[idx + 1]) {
                let headers = splitTableRow(trimmed).map(parseInline)
                idx += 2
                var rows: [[AttributedString]] = []
                while idx < lines.count {
                    let rowLine = lines[idx].trimmingCharacters(in: .whitespaces)
                    guard !rowLine.isEmpty, rowLine.contains("|") else { break }
                    rows.append(splitTableRow(rowLine).map(parseInline))
                    idx += 1
                }
                result.append(Block(id: blockId, kind: .table(headers: headers, rows: rows)))
                blockId += 1
                continue
            }
            if let entityMatch = VitalEntitySyntax.matchEntityLine(trimmed) {
                result.append(Block(id: blockId, kind: .entity(kind: entityMatch.kind, id: entityMatch.id)))
                blockId += 1
                idx += 1
                continue
            }
            if let imgMatch = matchImageLine(trimmed) {
                let attId = VitalEntitySyntax.uploadId(from: imgMatch.imageURL)
                result.append(Block(
                    id: blockId,
                    kind: .image(
                        alt: imgMatch.alt,
                        url: attId == nil ? imgMatch.imageURL : nil,
                        attachmentId: attId,
                        linkURL: imgMatch.linkURL
                    )
                ))
                blockId += 1
                idx += 1
                continue
            }
            if let heading = parseHeadingLine(trimmed) {
                result.append(Block(id: blockId, kind: .heading(heading.level, parseInline(heading.content))))
                blockId += 1; idx += 1; continue
            }
            if trimmed.hasPrefix("> ") {
                let raw = String(trimmed.dropFirst(2))
                let cleaned = VitalEntitySyntax.stripInlineEntityTokens(from: raw)
                if !cleaned.isEmpty {
                    result.append(Block(id: blockId, kind: .quote(parseInline(cleaned))))
                    blockId += 1
                }
                appendInlineEntities(in: raw)
                idx += 1; continue
            }
            if let item = parseChecklistLine(trimmed) {
                let raw = item.content
                let cleaned = VitalEntitySyntax.stripInlineEntityTokens(from: raw)
                if !cleaned.isEmpty {
                    result.append(Block(id: blockId, kind: .checklist(item.checked, parseInline(cleaned))))
                    blockId += 1
                }
                appendInlineEntities(in: raw)
                idx += 1; continue
            }
            if trimmed.hasPrefix("- ") || trimmed.hasPrefix("* ") {
                let raw = String(trimmed.dropFirst(2))
                let cleaned = VitalEntitySyntax.stripInlineEntityTokens(from: raw)
                if !cleaned.isEmpty {
                    result.append(Block(id: blockId, kind: .bullet(parseInline(cleaned))))
                    blockId += 1
                }
                appendInlineEntities(in: raw)
                idx += 1; continue
            }
            if let ord = matchOrderedLine(trimmed) {
                let cleaned = VitalEntitySyntax.stripInlineEntityTokens(from: ord.1)
                if !cleaned.isEmpty {
                    result.append(Block(id: blockId, kind: .ordered(ord.0, parseInline(cleaned))))
                    blockId += 1
                }
                appendInlineEntities(in: ord.1)
                idx += 1; continue
            }

            var para: [String] = [line]
            idx += 1
            while idx < lines.count {
                let nextLine = lines[idx]
                let next = nextLine.trimmingCharacters(in: .whitespaces)
                if next.isEmpty
                    || parseHeadingLine(next) != nil
                    || VitalEntitySyntax.parseOpeningFence(nextLine) != nil
                    || next.hasPrefix("> ")
                    || next.hasPrefix("- ") || next.hasPrefix("* ")
                    || next == "---" || next == "***"
                    || parseChecklistLine(next) != nil
                    || matchOrderedLine(next) != nil
                    || VitalEntitySyntax.matchEntityLine(next) != nil
                    || matchImageLine(next) != nil
                    || (next.contains("|") && idx + 1 < lines.count && isTableSeparator(lines[idx + 1])) {
                    break
                }
                para.append(nextLine)
                idx += 1
            }
            let joined = para.joined(separator: "\n")
            let cleaned = VitalEntitySyntax.stripInlineEntityTokens(from: joined)
            appendParagraphSegments(from: cleaned)
            appendInlineEntities(in: joined)
        }
        return result
    }

    private static func matchImageLine(_ line: String) -> (alt: String, imageURL: String, linkURL: String?)? {
        let ns = line as NSString
        let fullRange = NSRange(location: 0, length: ns.length)
        if let linkedRe = linkedImageLineRegex,
           let match = linkedRe.firstMatch(in: line, range: fullRange),
           match.numberOfRanges == 4 {
            let alt = ns.substring(with: match.range(at: 1))
            let imgURL = ns.substring(with: match.range(at: 2))
            let safeLinkURL = sanitizedImageLinkURL(ns.substring(with: match.range(at: 3)))
            return (alt, imgURL, safeLinkURL)
        }
        guard let re = imageLineRegex,
              let match = re.firstMatch(in: line, range: fullRange),
              match.numberOfRanges == 3 else { return nil }
        return (ns.substring(with: match.range(at: 1)), ns.substring(with: match.range(at: 2)), nil)
    }

    private func resolvedAssetURLString(attachmentId: String?) -> String? {
        guard let attachmentId, let assets else { return nil }
        return assets.first(where: { $0.attachmentId.lowercased() == attachmentId })?.url
    }

    private func headingFontSize(for level: Int) -> CGFloat {
        switch level {
        case 1: return fontSize + 6
        case 2: return fontSize + 3.5
        case 3: return fontSize + 1.5
        case 4: return fontSize + 0.5
        case 5: return fontSize
        default: return max(12, fontSize - 0.5)
        }
    }

    private func handleOpenURL(_ url: URL) {
        if url.scheme == nil, (url.host ?? "").isEmpty,
           let uploadId = VitalEntitySyntax.uploadId(from: url.absoluteString) ?? VitalEntitySyntax.uploadId(from: url.path) {
            if let resolver = resolveUploadURL {
                Task {
                    if let resolved = await resolver(uploadId),
                       let safeURL = VitalProtocol.externalSafeURL(resolved.absoluteString) {
                        NSWorkspace.shared.open(safeURL)
                    }
                }
            }
            return
        }
        if url.scheme?.lowercased() == "vital" {
            onOpenVitalURL?(url.absoluteString)
            return
        }
        if let safeURL = VitalProtocol.externalSafeURL(url.absoluteString) {
            NSWorkspace.shared.open(safeURL)
        }
    }

    var body: some View {
        let parsedBlocks = blockMemo.blocks(for: markdown)
        LazyVStack(alignment: .leading, spacing: 10) {
            ForEach(parsedBlocks) { block in
                switch block.kind {
                case .heading(let level, let attr):
                    Text(attr)
                        .font(.system(size: headingFontSize(for: level), weight: level <= 3 ? .bold : .semibold))
                        .foregroundStyle(level >= 5 ? Theme.muted : Theme.ink)
                        .padding(.top, level == 1 ? 8 : (level <= 3 ? 4 : 2))
                case .quote(let attr):
                    HStack(alignment: .top, spacing: 10) {
                        RoundedRectangle(cornerRadius: 1.5, style: .continuous)
                            .fill(Theme.accent.opacity(0.65))
                            .frame(width: 3)
                        Text(attr)
                            .font(.system(size: fontSize))
                            .foregroundStyle(Theme.muted)
                            .lineSpacing(4.5)
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 9)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Theme.surfaceSubtle, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                case .bullet(let attr):
                    HStack(alignment: .top, spacing: 8) {
                        Text("•")
                            .font(.system(size: fontSize, weight: .bold))
                            .foregroundStyle(Theme.accent)
                        Text(attr)
                            .font(.system(size: fontSize))
                            .foregroundStyle(Theme.ink)
                            .lineSpacing(4.5)
                    }
                case .ordered(let num, let attr):
                    HStack(alignment: .top, spacing: 8) {
                        Text("\(num).")
                            .font(.system(size: fontSize - 0.5, weight: .semibold).monospacedDigit())
                            .foregroundStyle(Theme.accent)
                            .frame(minWidth: 20, alignment: .trailing)
                        Text(attr)
                            .font(.system(size: fontSize))
                            .foregroundStyle(Theme.ink)
                            .lineSpacing(4.5)
                    }
                case .checklist(let checked, let attr):
                    HStack(alignment: .top, spacing: 8) {
                        Image(systemName: checked ? "checkmark.square.fill" : "square")
                            .font(.system(size: fontSize - 0.5))
                            .foregroundStyle(checked ? Theme.accent : Theme.tertiary)
                            .padding(.top, 2)
                        Text(attr)
                            .font(.system(size: fontSize))
                            .strikethrough(checked)
                            .foregroundStyle(checked ? Theme.muted : Theme.ink)
                            .lineSpacing(4.5)
                    }
                case .table(let headers, let rows):
                    ScrollView(.horizontal, showsIndicators: false) {
                        VStack(alignment: .leading, spacing: 0) {
                            HStack(spacing: 0) {
                                ForEach(Array(headers.enumerated()), id: \.offset) { _, h in
                                    Text(h)
                                        .font(.system(size: fontSize - 1, weight: .semibold))
                                        .foregroundStyle(Theme.ink)
                                        .padding(.horizontal, 10)
                                        .padding(.vertical, 6)
                                        .frame(minWidth: 96, alignment: .leading)
                                }
                            }
                            .background(Theme.surfaceSubtle)
                            ForEach(Array(rows.enumerated()), id: \.offset) { rIdx, row in
                                VitalDivider(style: .grid)
                                HStack(spacing: 0) {
                                    ForEach(Array(row.enumerated()), id: \.offset) { _, cell in
                                        Text(cell)
                                            .font(.system(size: fontSize - 1))
                                            .foregroundStyle(Theme.ink)
                                            .padding(.horizontal, 10)
                                            .padding(.vertical, 6)
                                            .frame(minWidth: 96, alignment: .leading)
                                    }
                                }
                                .background(rIdx % 2 == 1 ? Theme.surfaceSubtle.opacity(0.45) : Color.clear)
                            }
                        }
                        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Theme.lineSubtle, lineWidth: 0.5))
                        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                    }
                case .entity(let kind, let id):
                    entityChip(kind: kind, id: id)
                case .image(let alt, let directURL, let attId, let linkURL):
                    let urlStr = directURL ?? resolvedAssetURLString(attachmentId: attId)
                    MarkdownImageBlockView(
                        urlString: urlStr,
                        attachmentId: attId,
                        altText: alt,
                        linkURL: linkURL,
                        resolveUploadURL: resolveUploadURL
                    )
                case .code(let code):
                    ScrollView(.horizontal, showsIndicators: false) {
                        Text(code)
                            .font(.system(size: max(12, fontSize - 1.5), design: .monospaced))
                            .foregroundStyle(Theme.ink)
                            .textSelection(.enabled)
                            .padding(12)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Theme.surfaceSubtle, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                case .divider:
                    Rectangle()
                        .fill(Theme.paneSeparator)
                        .frame(height: 1)
                        .padding(.vertical, 6)
                case .paragraph(let attr):
                    Text(attr)
                        .font(.system(size: fontSize))
                        .foregroundStyle(Theme.ink)
                        .lineSpacing(5)
                }
            }
        }
        .textSelection(.enabled)
        .frame(maxWidth: .infinity, alignment: .leading)
        .environment(\.openURL, OpenURLAction { url in
            handleOpenURL(url)
            return .handled
        })
    }

    @ViewBuilder
    private func entityChip(kind: String, id: String) -> some View {
        let resolved: (title: String, isDone: Bool)? = {
            if kind == "task", let t = embeds?.tasks[id] {
                return (t.title, t.status == .done)
            }
            if kind == "inbox", let i = embeds?.inbox[id] {
                return (i.title, false)
            }
            return resolveEntity?(kind, id)
        }()
        let resolvedTitle = resolved?.title ?? "\(kind == "task" ? "任务" : "收集") #\(id.prefix(8))"
        let icon: String = {
            if kind == "task" {
                return (resolved?.isDone == true) ? "checkmark.circle.fill" : "circle"
            }
            return "doc.text"
        }()

        Button {
            onOpenEntity?(kind, id)
        } label: {
            HStack(spacing: 7) {
                Image(systemName: icon)
                    .font(.system(size: 12.5))
                    .foregroundStyle(Theme.accent)
                Text(resolvedTitle)
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(Theme.ink)
                    .lineLimit(1)
                Spacer(minLength: 4)
                Text(kind == "task" ? "待办引用" : "收集引用")
                    .font(.system(size: 10.5))
                    .foregroundStyle(Theme.tertiary)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .background(Theme.selected, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
        }
        .buttonStyle(.plain)
    }
}

private struct MarkdownImageBlockView: View {
    let urlString: String?
    let attachmentId: String?
    let altText: String
    let linkURL: String?
    var resolveUploadURL: ((String) async -> URL?)? = nil

    @Environment(\.openURL) private var openURL

    var body: some View {
        let content = VStack(alignment: .leading, spacing: 4) {
            CachedRemoteImageView(
                urlString: urlString,
                attachmentId: attachmentId,
                altText: altText,
                resolveRefreshURL: resolveUploadURL
            )
            if !altText.isEmpty {
                Text(altText)
                    .font(.system(size: 11.5))
                    .foregroundStyle(Theme.tertiary)
            }
        }

        if let linkURL,
           let destination = URL(string: linkURL),
           MarkdownDocumentView.isAllowedMarkdownLink(destination) {
            Button {
                openURL(destination)
            } label: {
                content
            }
            .buttonStyle(.plain)
            .help(linkURL)
        } else {
            content
        }
    }
}
