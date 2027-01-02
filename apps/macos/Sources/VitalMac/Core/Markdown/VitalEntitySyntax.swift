import Foundation

/// Single source of truth for Vital Markdown entity reference syntax (`[[task:<uuid>]]`, `[[inbox:<uuid>]]`),
/// first-party upload paths (`/api/v1/uploads/<uuid>`), and CommonMark code-fence / code-span scanning.
/// Shared by both `VitalMarkdownEditor` (`VitalWikiLinkResolver`, `VitalMarkdownImageBridge`) and `MarkdownDocumentView`.
enum VitalEntitySyntax {
    struct EntityRef: Hashable, Sendable {
        let kind: String
        let id: String

        var key: String { "\(kind):\(id)" }
    }

    enum CodeSplitSegment: Equatable, Sendable {
        case text(String)
        case code(String)
    }

    private enum RawSegment {
        case text(Range<Int>)
        case inlineCode(Range<Int>)
        case fencedCode(Range<Int>, newlineCount: Int)
    }

    static let entityInlineRegex = try! NSRegularExpression(
        pattern: #"\[\[(task|inbox):([0-9a-fA-F-]{36})\]\]"#,
        options: []
    )

    static let entityLineRegex = try! NSRegularExpression(
        pattern: #"^\[\[(task|inbox):([0-9a-fA-F-]{36})\]\]$"#,
        options: []
    )

    static let entityBareRegex = try! NSRegularExpression(
        pattern: #"^(task|inbox):([0-9a-fA-F-]{36})$"#,
        options: []
    )

    static let uploadPathRegex = try! NSRegularExpression(
        pattern: #"^/api/v1/uploads/([0-9a-fA-F-]{36})$"#,
        options: []
    )

    /// Parses bare `task:<uuid>` or `inbox:<uuid>` (used inside `[[...]]` wiki-links).
    static func parseEntity(_ raw: String) -> (kind: String, id: String)? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let ns = trimmed as NSString
        guard let match = entityBareRegex.firstMatch(in: trimmed, range: NSRange(location: 0, length: ns.length)),
              match.numberOfRanges == 3 else {
            return nil
        }
        return (
            ns.substring(with: match.range(at: 1)).lowercased(),
            ns.substring(with: match.range(at: 2)).lowercased()
        )
    }

    /// Matches a standalone `[[task:<uuid>]]` or `[[inbox:<uuid>]]` line.
    static func matchEntityLine(_ line: String) -> EntityRef? {
        let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
        let ns = trimmed as NSString
        guard let match = entityLineRegex.firstMatch(in: trimmed, range: NSRange(location: 0, length: ns.length)),
              match.numberOfRanges == 3 else {
            return nil
        }
        return EntityRef(
            kind: ns.substring(with: match.range(at: 1)).lowercased(),
            id: ns.substring(with: match.range(at: 2)).lowercased()
        )
    }

    /// Extracts the attachment UUID from a first-party `/api/v1/uploads/<uuid>` path.
    static func uploadId(from raw: String) -> String? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let ns = trimmed as NSString
        guard let match = uploadPathRegex.firstMatch(in: trimmed, range: NSRange(location: 0, length: ns.length)),
              match.numberOfRanges == 2 else {
            return nil
        }
        return ns.substring(with: match.range(at: 1)).lowercased()
    }

    /// Parses a CommonMark fenced code opening line (`0..3` leading spaces, `>= 3` backticks or tildes;
    /// backtick fences forbid backticks in the info string).
    static func parseOpeningFence(_ line: String) -> (char: Character, length: Int)? {
        let bytes = Array(line.utf8)
        let n = bytes.count
        var end = n
        if end > 0 && bytes[end - 1] == 0x0A { end -= 1 }
        if end > 0 && bytes[end - 1] == 0x0D { end -= 1 }

        var p = 0
        var leadingSpaces = 0
        while p < end && bytes[p] == 0x20 && leadingSpaces < 4 {
            p += 1
            leadingSpaces += 1
        }
        guard leadingSpaces <= 3, p < end else { return nil }
        let ch = bytes[p]
        guard ch == 0x60 || ch == 0x7E else { return nil }

        var q = p
        while q < end && bytes[q] == ch { q += 1 }
        let runLen = q - p
        guard runLen >= 3 else { return nil }

        if ch == 0x60 {
            var r = q
            while r < end {
                if bytes[r] == 0x60 { return nil }
                r += 1
            }
        }
        return (ch == 0x60 ? "`" : "~", runLen)
    }

    /// Returns true if `line` is a valid CommonMark closing fence for an opening fence with `char` and `minLength`.
    static func isClosingFence(_ line: String, char: Character, minLength: Int) -> Bool {
        let targetByte: UInt8 = (char == "`") ? 0x60 : 0x7E
        let bytes = Array(line.utf8)
        var end = bytes.count
        if end > 0 && bytes[end - 1] == 0x0A { end -= 1 }
        if end > 0 && bytes[end - 1] == 0x0D { end -= 1 }

        var p = 0
        var leadingSpaces = 0
        while p < end && bytes[p] == 0x20 && leadingSpaces < 4 {
            p += 1
            leadingSpaces += 1
        }
        guard leadingSpaces <= 3, p < end, bytes[p] == targetByte else { return false }

        var q = p
        while q < end && bytes[q] == targetByte { q += 1 }
        guard (q - p) >= minLength else { return false }

        var r = q
        while r < end && (bytes[r] == 0x20 || bytes[r] == 0x09) { r += 1 }
        return r == end
    }

    /// Splits Markdown text into alternating non-code `.text` and `.code` (fenced block or inline backtick span)
    /// segments in O(n) time so inline regex parsers never match inside code examples.
    static func splitCodeAndText(in text: String) -> [CodeSplitSegment] {
        guard !text.isEmpty else { return [] }
        guard text.contains("`") || text.contains("~") else { return [.text(text)] }
        let bytes = Array(text.utf8)
        let raw = scanRawSegments(bytes: bytes)
        var segments: [CodeSplitSegment] = []
        segments.reserveCapacity(raw.count)
        for seg in raw {
            switch seg {
            case .text(let range):
                guard !range.isEmpty else { continue }
                let str = String(decoding: bytes[range], as: UTF8.self)
                if case .text(let prev) = segments.last {
                    segments[segments.count - 1] = .text(prev + str)
                } else {
                    segments.append(.text(str))
                }
            case .inlineCode(let range), .fencedCode(let range, _):
                guard !range.isEmpty else { continue }
                segments.append(.code(String(decoding: bytes[range], as: UTF8.self)))
            }
        }
        return segments
    }

    /// Strips CommonMark fenced code blocks (` ``` ` / `~~~`) and inline backtick code spans in O(n) time
    /// so entity tokens inside code examples never produce clickable chips.
    static func stripCodeBlocksAndSpans(from text: String) -> String {
        guard text.contains("`") || text.contains("~") else { return text }
        let bytes = Array(text.utf8)
        let raw = scanRawSegments(bytes: bytes)
        var out: [UInt8] = []
        out.reserveCapacity(bytes.count)
        let lf: UInt8 = 0x0A
        let space: UInt8 = 0x20

        for seg in raw {
            switch seg {
            case .text(let range):
                out.append(contentsOf: bytes[range])
            case .inlineCode:
                out.append(space)
            case .fencedCode(_, let newlineCount):
                if newlineCount > 0 {
                    for _ in 0..<newlineCount {
                        out.append(lf)
                    }
                } else {
                    out.append(lf)
                }
            }
        }
        return String(decoding: out, as: UTF8.self)
    }

    /// Extracts deduplicated `[[task:<uuid>]]` / `[[inbox:<uuid>]]` references in first-seen order,
    /// ignoring fenced code blocks and inline code spans.
    static func extractEntityRefs(from text: String) -> [EntityRef] {
        guard !text.isEmpty, text.contains("[[") else { return [] }
        let filtered = stripCodeBlocksAndSpans(from: text)
        guard filtered.contains("[[") else { return [] }
        let ns = filtered as NSString
        let matches = entityInlineRegex.matches(in: filtered, range: NSRange(location: 0, length: ns.length))
        guard !matches.isEmpty else { return [] }

        var seen = Set<String>()
        var result: [EntityRef] = []
        result.reserveCapacity(matches.count)
        for match in matches where match.numberOfRanges == 3 {
            let kind = ns.substring(with: match.range(at: 1)).lowercased()
            let id = ns.substring(with: match.range(at: 2)).lowercased()
            let ref = EntityRef(kind: kind, id: id)
            if seen.insert(ref.key).inserted {
                result.append(ref)
            }
        }
        return result
    }

    /// Strips `[[task:<uuid>]]` / `[[inbox:<uuid>]]` tokens outside fenced code blocks and inline code spans,
    /// preserving any entity tokens written inside code spans verbatim.
    static func stripInlineEntityTokens(from text: String) -> String {
        guard text.contains("[[") else {
            return text.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        if !text.contains("`") && !text.contains("~") {
            let ns = text as NSString
            let replaced = entityInlineRegex.stringByReplacingMatches(
                in: text,
                range: NSRange(location: 0, length: ns.length),
                withTemplate: ""
            )
            return replaced.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        var rebuilt = ""
        rebuilt.reserveCapacity(text.count)
        for segment in splitCodeAndText(in: text) {
            switch segment {
            case .code(let codeStr):
                rebuilt.append(codeStr)
            case .text(let plain):
                if plain.contains("[[") {
                    let ns = plain as NSString
                    rebuilt.append(
                        entityInlineRegex.stringByReplacingMatches(
                            in: plain,
                            range: NSRange(location: 0, length: ns.length),
                            withTemplate: ""
                        )
                    )
                } else {
                    rebuilt.append(plain)
                }
            }
        }
        return rebuilt.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    // MARK: - Shared CommonMark Scanner

    private static func scanRawSegments(bytes: [UInt8]) -> [RawSegment] {
        let n = bytes.count
        guard n > 0 else { return [] }

        let backtick: UInt8 = 0x60 // `
        let tilde: UInt8 = 0x7E    // ~
        let space: UInt8 = 0x20    // ' '
        let tab: UInt8 = 0x09      // '\t'
        let lf: UInt8 = 0x0A       // '\n'
        let cr: UInt8 = 0x0D       // '\r'
        let backslash: UInt8 = 0x5C // '\'

        // Phase 1: Partition into fenced code blocks vs non-fenced regions.
        enum Phase1Chunk {
            case nonFenced(Range<Int>)
            case fenced(Range<Int>, newlineCount: Int)
        }

        var chunks: [Phase1Chunk] = []
        var inFence = false
        var fenceChar: UInt8 = 0
        var fenceLen = 0
        var currentFenceStart = 0
        var currentFenceNewlines = 0
        var nonFencedStart: Int? = nil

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
                currentFenceNewlines += 1
                if leadingSpaces <= 3 && p < contentEnd && bytes[p] == fenceChar {
                    var q = p
                    while q < contentEnd && bytes[q] == fenceChar { q += 1 }
                    if (q - p) >= fenceLen {
                        var r = q
                        while r < contentEnd && (bytes[r] == space || bytes[r] == tab) { r += 1 }
                        if r == contentEnd {
                            inFence = false
                            chunks.append(.fenced(currentFenceStart..<nextLineStart, newlineCount: currentFenceNewlines))
                            lineStart = nextLineStart
                            continue
                        }
                    }
                }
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
                        if let start = nonFencedStart {
                            chunks.append(.nonFenced(start..<lineStart))
                            nonFencedStart = nil
                        }
                        inFence = true
                        fenceChar = ch
                        fenceLen = runLen
                        currentFenceStart = lineStart
                        currentFenceNewlines = 1
                        lineStart = nextLineStart
                        continue
                    }
                }
            }

            if nonFencedStart == nil {
                nonFencedStart = lineStart
            }
            lineStart = nextLineStart
        }

        if inFence {
            chunks.append(.fenced(currentFenceStart..<n, newlineCount: currentFenceNewlines))
        } else if let start = nonFencedStart {
            chunks.append(.nonFenced(start..<n))
        }

        // Phase 2: Within each non-fenced chunk, scan inline backtick code spans in O(n) within paragraph boundaries.
        var segments: [RawSegment] = []

        func isBlankLineStart(at index: Int, limit: Int) -> Bool {
            var j = index
            while j < limit && (bytes[j] == space || bytes[j] == tab || bytes[j] == cr) { j += 1 }
            return j < limit && bytes[j] == lf
        }

        for chunk in chunks {
            switch chunk {
            case .fenced(let range, let newlineCount):
                segments.append(.fencedCode(range, newlineCount: newlineCount))
            case .nonFenced(let range):
                let limit = range.upperBound
                var i = range.lowerBound
                var textRunStart = i
                var unmatchedLengths = Set<Int>()

                while i < limit {
                    let b = bytes[i]
                    if b == lf {
                        i += 1
                        if isBlankLineStart(at: i, limit: limit) {
                            unmatchedLengths.removeAll(keepingCapacity: true)
                        }
                        continue
                    }
                    if b == backslash && i + 1 < limit && (bytes[i + 1] == backslash || bytes[i + 1] == backtick) {
                        i += 2
                        continue
                    }
                    if b == backtick {
                        var runEnd = i
                        while runEnd < limit && bytes[runEnd] == backtick { runEnd += 1 }
                        let k = runEnd - i

                        var closingEnd: Int? = nil
                        if !unmatchedLengths.contains(k) {
                            var scan = runEnd
                            while scan < limit {
                                if bytes[scan] == lf && isBlankLineStart(at: scan + 1, limit: limit) {
                                    break
                                }
                                if bytes[scan] == backtick {
                                    var closeEnd = scan
                                    while closeEnd < limit && bytes[closeEnd] == backtick { closeEnd += 1 }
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
                            if textRunStart < i {
                                segments.append(.text(textRunStart..<i))
                            }
                            segments.append(.inlineCode(i..<end))
                            i = end
                            textRunStart = i
                        } else {
                            i = runEnd
                        }
                        continue
                    }
                    i += 1
                }

                if textRunStart < limit {
                    segments.append(.text(textRunStart..<limit))
                }
            }
        }

        return segments
    }
}
