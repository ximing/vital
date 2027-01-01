//
//  SmartPaste.swift
//  MarkdownEngine
//
//  Created by Luca Chen on 22.12.26.
//
//  A paste into a list item, a heading or a quote, without the marker the line
//  already has: `- ` plus "- milk" is `- milk`. The line decides the kind, the
//  paste keeps its nesting and its ticked boxes. Pure: text in, text out.
//

import Foundation

enum SmartPaste {
    struct Result: Equatable {
        /// What to replace: the selection, or from the task box on when that changes too.
        var range: NSRange
        var text: String
    }

    /// `pasted` made to fit the line `selection` starts on. Its first line may
    /// carry its indentation; without a list to fit, that is dropped.
    /// Lines after the first still need the quote's `>` (`blockquoteContinuedPaste`).
    static func adapt(_ pasted: String, replacing selection: NSRange, in document: String,
                      listHelpers: Bool) -> Result {
        let ns = document as NSString
        let plain = Result(range: selection, text: String(pasted.drop { $0 == " " || $0 == "\t" }))
        guard selection.location >= 0, NSMaxRange(selection) <= ns.length else { return plain }
        let lineStart = ns.lineRange(for: NSRange(location: selection.location, length: 0)).location
        // Only what stands before the caret counts: a selected marker is replaced.
        var line = ns.substring(with: NSRange(location: lineStart, length: selection.location - lineStart))
        var result = plain
        var source = pasted
        guard !isInsideLinkOrCode(line) else { return plain }

        if let quote = prefix(MarkdownLists.blockquoteRegex, of: line) {
            line = String(line.dropFirst(quote.count))
            source = unquoted(source, levels: quote.filter { $0 == ">" }.count)
            result.text = String(source.drop { $0 == " " || $0 == "\t" })
        }

        // A marker selected with its text was meant to be replaced with it.
        let replaced = ns.substring(with: selection)
        guard Item(replaced) == nil, prefix(headingRegex, of: replaced) == nil else { return result }

        if prefix(headingRegex, of: line) != nil {
            if let marker = prefix(headingRegex, of: result.text) {
                result.text.removeFirst(marker.count)
            } else if !result.text.contains("\n"), let item = Item(result.text), item.number == nil {
                result.text = item.content
            }
            return result
        }

        guard listHelpers, let target = Item(line) else { return result }
        if let marker = prefix(headingRegex, of: result.text) {
            result.text.removeFirst(marker.count)
            return result
        }
        let lines = source.components(separatedBy: "\n")
        if let first = Item(lines[0]) {
            // One number alone may belong to the text ("2. Bundesliga"): only a list's
            // own start goes, and only where an item starts. Numbers that do not
            // count on were given by hand (55, then 32) and are never replaced.
            if let number = first.number {
                let isCounted = countsOn(from: number, first, lines)
                guard isCounted ?? (number == 1 && target.content.isEmpty) else { return result }
            }
            return adapt(first, lines, to: target, after: NSMaxRange(selection), in: ns, result)
        }
        // `[ ] milk`, copied without its bullet.
        if target.box != nil, let first = Item("- " + result.text.prefix { $0 != "\n" }), first.box != nil {
            var items = result.text.components(separatedBy: "\n")
            items[0] = "- " + items[0]
            return adapt(first, items, to: target, after: NSMaxRange(selection), in: ns, result)
        }
        return result
    }

    /// The caret stands in `[[…`, or right behind a `(`, `[` or backtick.
    private static func isInsideLinkOrCode(_ before: String) -> Bool {
        if let last = before.last, "([`".contains(last) { return true }
        guard let open = before.range(of: "[[", options: .backwards) else { return false }
        return !before[open.upperBound...].contains("]]")
    }

    // MARK: Lists

    private struct Item {
        let indent: String
        let marker: String
        let box: String?
        let content: String

        init?(_ line: String) {
            let ns = line as NSString
            guard let match = SmartPaste.itemRegex.firstMatch(in: line, range: NSRange(location: 0, length: ns.length))
            else { return nil }
            indent = ns.substring(with: match.range(at: 1))
            marker = ns.substring(with: match.range(at: 2))
            box = match.range(at: 3).location == NSNotFound ? nil : ns.substring(with: match.range(at: 3))
            content = ns.substring(from: NSMaxRange(match.range))
            if isDate { return nil }
        }

        var number: Int? { Int(marker.dropLast()) }
        /// As the editor writes it: `-` for a pasted `•`, `1.` for `1)`.
        var ownMarker: String { number.map { "\($0)." } ?? (marker == "•" ? "-" : marker) }

        /// "24. Dezember" and "24. 12. 2026" start with a day, not with an item's number.
        private var isDate: Bool {
            guard let number, (1...31).contains(number), marker.hasSuffix("."), box == nil else { return false }
            if content.range(of: #"^(0?[1-9]|1[0-2])\.(\s|\d|$)"#, options: .regularExpression) != nil { return true }
            let word = content.prefix { $0.isLetter }.lowercased()
            return !word.isEmpty && SmartPaste.monthNames.contains(word)
        }
    }

    private static func adapt(_ first: Item, _ lines: [String], to target: Item, after end: Int,
                              in document: NSString, _ plain: Result) -> Result {
        let atStart = target.content.isEmpty
        var number = target.number
        func item(_ box: String?, _ content: String) -> String {
            let marker = number.map { "\($0)." } ?? target.ownMarker
            return target.indent + marker + " " + (box ?? target.box.map { _ in "[ ]" }).map { $0 + " " }.orEmpty + content
        }

        // The other lines, down to the first that belongs to no list.
        var rest: [String] = []
        var isList = true
        var fence = openingFence(first.content)
        let isRoot = { (line: Item) in line.indent.count <= first.indent.count }
        // Several items go below an item that has text already, not into it.
        let below = !atStart && restOfLineIsBlank(document, from: end)
            && lines.dropFirst().contains { Item($0).map(isRoot) ?? false }
        if below { number = number.map { $0 + 1 } }
        let opening = below ? "\n" + item(first.box, first.content) : first.content

        for line in lines.dropFirst() {
            let isBlank = line.allSatisfy(\.isWhitespace)
            // Code in an item moves with it and is never read as items.
            let start = line.drop { $0 == " " || $0 == "\t" }
            let opened = line.first?.isWhitespace == true ? openingFence(start) : nil
            if isList, fence != nil || opened != nil {
                if let open = fence {
                    if start.hasPrefix(open), start.allSatisfy({ $0 == open.first || $0.isWhitespace }) { fence = nil }
                } else {
                    fence = opened
                }
                rest.append(isBlank ? line : target.indent + (line.hasPrefix(first.indent) ? String(line.dropFirst(first.indent.count)) : line))
                continue
            }
            if isList, !isBlank, Item(line) == nil, line.first?.isWhitespace != true { isList = false }
            guard isList, !isBlank else { rest.append(line); continue }
            if let next = Item(line), isRoot(next) {
                number = number.map { $0 + 1 }
                rest.append(item(next.box, next.content))
            } else {
                // Nested, or an item's own further text: moved with the list, otherwise as it was.
                let moved = target.indent + (line.hasPrefix(first.indent) ? String(line.dropFirst(first.indent.count)) : line)
                guard let next = Item(moved) else { rest.append(moved); continue }
                rest.append(next.indent + next.ownMarker + " " + next.box.map { $0 + " " }.orEmpty + next.content)
            }
        }

        var result = plain
        result.text = ([opening] + rest).joined(separator: "\n")
        guard atStart, let box = first.box else { return result }
        result.text = box + " " + result.text
        if let own = target.box {
            // The line's box gives way to the pasted one, which may be ticked.
            let start = document.range(of: own, options: .backwards,
                                       range: NSRange(location: 0, length: plain.range.location)).location
            result.range = NSRange(location: start, length: NSMaxRange(plain.range) - start)
        }
        return result
    }

    /// Whether every number after `first` carries it on: a counted list, not text
    /// with a number and not numbers given by hand. Nil without another number.
    private static func countsOn(from number: Int, _ first: Item, _ lines: [String]) -> Bool? {
        var last = number
        var isCounted: Bool?
        for line in lines.dropFirst() where !line.allSatisfy(\.isWhitespace) {
            if let next = Item(line), next.indent.count <= first.indent.count {
                guard let number = next.number else { continue }
                guard number == last || number == last + 1 else { return false }
                last = number
                isCounted = true
            } else if line.first?.isWhitespace != true {
                break
            }
        }
        return isCounted
    }

    /// The run of backticks or tildes that opens a code block on `line`.
    private static func openingFence(_ line: some StringProtocol) -> String? {
        guard let mark = line.first, mark == "`" || mark == "~" else { return nil }
        let run = line.prefix { $0 == mark }
        guard run.count >= 3, mark == "~" || !line.dropFirst(run.count).contains("`") else { return nil }
        return String(run)
    }

    private static func restOfLineIsBlank(_ document: NSString, from location: Int) -> Bool {
        let line = document.lineRange(for: NSRange(location: location, length: 0))
        return document.substring(with: NSRange(location: location, length: NSMaxRange(line) - location))
            .allSatisfy(\.isWhitespace)
    }

    // MARK: Quotes

    /// `text` with up to `levels` of its `>` taken off, as many as every line has.
    private static func unquoted(_ text: String, levels: Int) -> String {
        var lines = text.components(separatedBy: "\n")
        for _ in 0..<levels {
            let written = lines.filter { !$0.allSatisfy(\.isWhitespace) }
            guard !written.isEmpty, written.allSatisfy({ prefix(oneQuoteRegex, of: $0) != nil }) else { break }
            lines = lines.map { String($0.dropFirst(prefix(oneQuoteRegex, of: $0)?.count ?? 0)) }
        }
        return lines.joined(separator: "\n")
    }

    // MARK: Patterns

    private static let itemRegex = try! NSRegularExpression(
        pattern: #"^([ \t]*)(\d{1,9}[.)]|[-•*+])[ \t]+(?:(\[[ xX]\])[ \t]+)?"#)
    private static let headingRegex = try! NSRegularExpression(pattern: #"^ {0,3}#{1,6}[ \t]+"#)
    private static let oneQuoteRegex = try! NSRegularExpression(pattern: #"^ {0,3}>[ \t]?"#)

    private static func prefix(_ regex: NSRegularExpression, of text: String) -> String? {
        let ns = text as NSString
        return regex.firstMatch(in: text, range: NSRange(location: 0, length: ns.length)).map { ns.substring(with: $0.range) }
    }

    /// Month names, long and short, of the languages that write a day as "24.".
    private static let monthNames: Set<String> = Set(
        ["de", "da", "nb", "fi", "cs", "sk", "hr", "sl", "et", "lv", "is"].flatMap { language -> [String] in
            var calendar = Calendar(identifier: .gregorian)
            calendar.locale = Locale(identifier: language)
            return (calendar.monthSymbols + calendar.shortMonthSymbols)
                .map { $0.trimmingCharacters(in: CharacterSet(charactersIn: ".")).lowercased() }
        })
}

private extension Optional where Wrapped == String {
    var orEmpty: String { self ?? "" }
}
