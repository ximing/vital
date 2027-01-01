//
//  OrderedListCount.swift
//  MarkdownEngine
//
//  Created by Nicolas Mallinckrodt on 30.12.26.
//

/// The numbers one run of ordered items shows, item by item from the top.
///
/// Return in the middle of a list writes the next number and leaves the items below
/// as they are (`1. 2. 3. 3. 4.`), and a list may be typed `1. 1. 1.`: such a number
/// was never meant, so it is counted. Every other number is content and stays as
/// written: someone who types 55 and then 32 means 55 and 32.
struct OrderedListCount {
    private var seen: Set<Int> = []
    private var last: (written: Int, shown: Int)?
    /// The run went back to a number it had not had. Only a person writes that, so
    /// from there on a repeated number is meant as well.
    private var isAuthored = false

    /// What the next item, written `number`, shows.
    mutating func next(_ number: Int) -> Int {
        var shown = number
        if let last {
            if !isAuthored, number &- 1 == last.written || seen.contains(number) {
                shown = last.shown &+ 1
            } else if number < last.written, !seen.contains(number) {
                isAuthored = true
            }
        }
        seen.insert(number)
        last = (number, shown)
        return shown
    }
}
