//
//  ListNumberSettling.swift
//  MarkdownEngine
//
//  Created by Luca Chen on 30.12.26.
//

import AppKit

/// Keeps an ascending list ascending when an edit takes an item out of it.
///
/// Return leaves the numbers below the new item as they are (`1 2 3 4 3 4`) and the
/// screen counts them (`OrderedListCount`). With the first new item gone the text is
/// `1 2 4 3 4`, which reads as numbered by hand. Only before that edit is it known
/// that nobody meant those numbers, so the ones on screen are written into the text.
enum ListNumberSettling {
    struct Edit: Equatable {
        let range: NSRange
        let number: String
    }

    private struct Line {
        /// Nil for text, which ends a list. Blank lines are not kept: they do not.
        var indent: Int?
        var number: Int?
        var digits = NSRange(location: NSNotFound, length: 0)
    }

    private struct Item {
        let line: Int
        let run: Int
        let shown: Int
    }

    /// The numbers to write before `range` becomes `replacement`: below it, and only
    /// where the text differs from the number on screen. Empty for nearly every edit.
    static func edits(before range: NSRange, becomes replacement: String, in ns: NSString) -> [Edit] {
        guard NSMaxRange(range) <= ns.length, canRemoveItem(range, in: ns) else { return [] }
        let region = listRegion(around: range, in: ns)
        let before = lines(of: ns.substring(with: region) as NSString, at: region.location)
        let afterText = (ns.substring(with: region) as NSString).replacingCharacters(
            in: NSRange(location: range.location - region.location, length: range.length), with: replacement)
        var after = lines(of: afterText as NSString, at: region.location)
        guard losesItem(before, after) else { return [] }

        let shownBefore = numbered(before)
        guard isAscending(shownBefore), !isAscending(numbered(after)) else { return [] }

        let shift = replacement.utf16.count - range.length
        var survivors: [Int: Int] = [:]
        for (index, line) in after.enumerated() where line.number != nil { survivors[line.digits.location] = index }
        var edits: [Edit] = []
        for item in shownBefore {
            let line = before[item.line]
            guard line.digits.location >= NSMaxRange(range), line.number != item.shown,
                  let index = survivors[line.digits.location + shift] else { continue }
            after[index].number = item.shown
            edits.append(Edit(range: line.digits, number: String(item.shown)))
        }
        return isAscending(numbered(after)) ? edits : []
    }

    /// Typing inside an item's text changes no list: answered from one line.
    private static func canRemoveItem(_ range: NSRange, in ns: NSString) -> Bool {
        if range.length > 0,
           ns.rangeOfCharacter(from: .newlines, options: [], range: range).location != NSNotFound { return true }
        let lineRange = ns.lineRange(for: NSRange(location: range.location, length: 0))
        let line = ns.substring(with: lineRange)
        guard let match = MarkdownASTStyler.seedOrderedLineRegex.firstMatch(
            in: line, range: NSRange(location: 0, length: lineRange.length)) else { return false }
        return range.location < lineRange.location + NSMaxRange(match.range)
    }

    /// The lines `range` touches and the list and blank lines around them.
    private static func listRegion(around range: NSRange, in ns: NSString) -> NSRange {
        func continues(_ lineRange: NSRange) -> Bool {
            let line = ns.substring(with: lineRange)
            return line.allSatisfy(\.isWhitespace) || MarkdownASTStyler.seedOrderedLineRegex.firstMatch(
                in: line, range: NSRange(location: 0, length: lineRange.length)) != nil
        }
        let touched = ns.lineRange(for: range)
        var start = touched.location
        while start > 0 {
            let line = ns.lineRange(for: NSRange(location: start - 1, length: 0))
            guard continues(line) else { break }
            start = line.location
        }
        var end = NSMaxRange(touched)
        while end < ns.length {
            let line = ns.lineRange(for: NSRange(location: end, length: 0))
            guard continues(line) else { break }
            end = NSMaxRange(line)
        }
        return NSRange(location: start, length: end - start)
    }

    private static func lines(of text: NSString, at offset: Int) -> [Line] {
        var result: [Line] = []
        var location = 0
        while location < text.length {
            let lineRange = text.lineRange(for: NSRange(location: location, length: 0))
            location = NSMaxRange(lineRange)
            let line = text.substring(with: lineRange)
            if line.allSatisfy(\.isWhitespace) { continue }
            guard let match = MarkdownASTStyler.seedOrderedLineRegex.firstMatch(
                in: line, range: NSRange(location: 0, length: lineRange.length)) else {
                result.append(Line())
                continue
            }
            var item = Line(indent: match.range(at: 1).location)
            let digits = match.range(at: 2)
            if digits.location != NSNotFound {
                item.number = Int((line as NSString).substring(with: digits))
                item.digits = NSRange(location: offset + lineRange.location + digits.location, length: digits.length)
            }
            result.append(item)
        }
        return result
    }

    /// Fewer numbered items at some indent than before.
    private static func losesItem(_ before: [Line], _ after: [Line]) -> Bool {
        func count(_ lines: [Line]) -> [Int: Int] {
            lines.reduce(into: [:]) { if $1.number != nil, let indent = $1.indent { $0[indent, default: 0] += 1 } }
        }
        let left = count(after)
        return count(before).contains { left[$0.key, default: 0] < $0.value }
    }

    /// What the styler draws beside each item (`computeOrderedDisplayNumbers`).
    private static func numbered(_ lines: [Line]) -> [Item] {
        var result: [Item] = []
        var runs: [Int: (run: Int, count: OrderedListCount)] = [:]
        for (index, line) in lines.enumerated() {
            guard let indent = line.indent else { runs = [:]; continue }
            if let number = line.number {
                var run = runs[indent] ?? (index, OrderedListCount())
                result.append(Item(line: index, run: run.run, shown: run.count.next(number)))
                runs[indent] = run
            } else {
                runs[indent] = nil
            }
            for key in runs.keys where key > indent { runs[key] = nil }
        }
        return result
    }

    private static func isAscending(_ items: [Item]) -> Bool {
        var last: [Int: Int] = [:]
        for item in items {
            if let previous = last[item.run], item.shown <= previous { return false }
            last[item.run] = item.shown
        }
        return true
    }
}

extension NativeTextViewCoordinator {
    /// Runs before an edit is applied, in its undo step. Everything it writes lies
    /// below `range`, so the edit's own positions stay right.
    func settleListNumbers(_ textView: NSTextView, before range: NSRange, becomes replacement: String?) {
        guard let replacement, let storage = textView.textStorage,
              !isSettlingListNumbers, !isDroppingText, !isWritingToolsActive,
              !configuration.rawSourceMode, !textView.hasMarkedText(),
              textView.selectedRanges.count == 1,
              textView.undoManager?.isUndoing != true, textView.undoManager?.isRedoing != true
        else { return }
        // Only a number that is really painted over: code and tasks have none.
        let edits = ListNumberSettling.edits(before: range, becomes: replacement, in: storage.string as NSString)
            .filter { edit in
                let painted = storage.attribute(.orderedMarker, at: edit.range.location, effectiveRange: nil) as? String
                return painted.map { $0.dropLast() == edit.number } ?? false
            }
        guard !edits.isEmpty else { return }

        let wasProgrammatic = isProgrammaticEdit
        isSettlingListNumbers = true
        isProgrammaticEdit = true
        defer {
            isSettlingListNumbers = false
            isProgrammaticEdit = wasProgrammatic
        }
        // Back to front, so the ranges stay valid.
        let ordered = Array(edits.reversed())
        textView.breakUndoCoalescing()
        guard textView.shouldChangeText(inRanges: ordered.map { NSValue(range: $0.range) },
                                        replacementStrings: ordered.map(\.number)) else { return }
        storage.beginEditing()
        for edit in ordered { storage.replaceCharacters(in: edit.range, with: edit.number) }
        storage.endEditing()
        textView.didChangeText()
        textView.breakUndoCoalescing()
    }
}
