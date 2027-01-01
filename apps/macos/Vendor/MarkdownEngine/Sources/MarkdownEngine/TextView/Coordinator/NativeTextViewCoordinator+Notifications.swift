//
//  NativeTextViewCoordinator+Notifications.swift
//  MarkdownEngine
//
//  Created by Luca Chen on 16.03.26.
//
//  Bus-notification handlers wired up by `subscribeToBusNotifications`.
//  These translate embedder-posted requests (apply bold / italic / heading
//  level) into the corresponding ContextMenu actions, and refresh styling
//  when the syntax highlighter signals an appearance change.
//

import AppKit

extension NativeTextViewCoordinator {
    private func ensureFirstResponderIfNeeded() {
        guard let tv = textView,
              tv.isEditable,
              let window = tv.window,
              window.firstResponder !== tv else { return }
        window.makeFirstResponder(tv)
    }

    @objc func handleBoldNotification(_ notification: Notification) {
        ensureFirstResponderIfNeeded()
        didMarkdownBold(nil)
    }

    @objc func handleItalicNotification(_ notification: Notification) {
        ensureFirstResponderIfNeeded()
        didMarkdownItalic(nil)
    }

    @objc func handleHighlightNotification(_ notification: Notification) {
        ensureFirstResponderIfNeeded()
        didMarkdownHighlight(nil)
    }

    @objc func handleHeadingNotification(_ notification: Notification) {
        guard let level = notification.userInfo?["level"] as? Int else { return }
        ensureFirstResponderIfNeeded()
        let item = NSMenuItem()
        item.tag = level
        didMarkdownHeading(item)
    }

    @objc func handleStrikethroughNotification(_ notification: Notification) {
        ensureFirstResponderIfNeeded()
        didMarkdownStrikethrough(nil)
    }

    @objc func handleInlineCodeNotification(_ notification: Notification) {
        ensureFirstResponderIfNeeded()
        didMarkdownInlineCode(nil)
    }

    @objc func handleBlockquoteNotification(_ notification: Notification) {
        ensureFirstResponderIfNeeded()
        didMarkdownBlockquote(nil)
    }

    @objc func handleUnorderedListNotification(_ notification: Notification) {
        ensureFirstResponderIfNeeded()
        didMarkdownUnorderedList(nil)
    }

    @objc func handleOrderedListNotification(_ notification: Notification) {
        ensureFirstResponderIfNeeded()
        didMarkdownOrderedList(nil)
    }

    @objc func handleLinkNotification(_ notification: Notification) {
        ensureFirstResponderIfNeeded()
        didMarkdownLink(notification)
    }

    @objc func handleCodeBlockNotification(_ notification: Notification) {
        ensureFirstResponderIfNeeded()
        didMarkdownCodeBlock(nil)
    }

    @objc func handleHorizontalRuleNotification(_ notification: Notification) {
        ensureFirstResponderIfNeeded()
        didMarkdownHorizontalRule(nil)
    }

    @objc func handleImageNotification(_ notification: Notification) {
        ensureFirstResponderIfNeeded()
        didMarkdownImage(notification)
    }

    @objc func handleInsertTextNotification(_ notification: Notification) {
        guard let textToInsert = notification.userInfo?["text"] as? String,
              !textToInsert.isEmpty,
              let tv = textView else { return }
        ensureFirstResponderIfNeeded()
        if tv.hasMarkedText() {
            tv.unmarkText()
        }
        let range = tv.selectedRange()
        let nsLen = (tv.string as NSString).length
        let clampedLoc = min(max(range.location, 0), nsLen)
        let clampedLen = min(max(range.length, 0), nsLen - clampedLoc)
        let safeRange = NSRange(location: clampedLoc, length: clampedLen)
        tv.breakUndoCoalescing()
        isProgrammaticEdit = true
        defer { isProgrammaticEdit = false }
        if tv.shouldChangeText(in: safeRange, replacementString: textToInsert) {
            tv.replaceCharacters(in: safeRange, with: textToInsert)
            tv.didChangeText()
            tv.breakUndoCoalescing()
            let newCaret = safeRange.location + (textToInsert as NSString).length
            let caretRange = NSRange(location: newCaret, length: 0)
            tv.setSelectedRange(caretRange)
            tv.scrollRangeToVisible(caretRange)
        }
    }

    @objc func handleAppearanceChange(_ notification: Notification) {
        guard let tv = textView else { return }
        // Only react if the notification came from our own text view or from nil (system-wide)
        if let sender = notification.object as? NSTextView, sender !== tv {
            return
        }
        let fullRange = NSRange(location: 0, length: (tv.string as NSString).length)
        restyleTextView(tv, paragraphCandidates: [fullRange])
    }
}
