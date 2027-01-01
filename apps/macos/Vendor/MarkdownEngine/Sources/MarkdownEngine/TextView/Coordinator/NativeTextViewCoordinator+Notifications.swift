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

    @objc func handleTaskListNotification(_ notification: Notification) {
        ensureFirstResponderIfNeeded()
        didMarkdownTaskList(nil)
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
        guard let rawText = notification.userInfo?["text"] as? String,
              !rawText.isEmpty,
              let tv = textView,
              tv.isEditable else { return }
        let stealFocus = notification.userInfo?["stealFocus"] as? Bool ?? true
        let appendIfUntouched = notification.userInfo?["appendIfUntouched"] as? Bool ?? false
        let ensureNewline = notification.userInfo?["ensureNewline"] as? Bool ?? false

        let wasFirstResponder = (tv.window?.firstResponder === tv)
        if stealFocus {
            ensureFirstResponderIfNeeded()
        }
        if tv.hasMarkedText() {
            tv.unmarkText()
        }
        let nsString = tv.string as NSString
        let nsLen = nsString.length
        let range = tv.selectedRange()
        let safeRange: NSRange
        if appendIfUntouched && !wasFirstResponder && range == NSRange(location: 0, length: 0) && nsLen > 0 {
            safeRange = NSRange(location: nsLen, length: 0)
        } else {
            let clampedLoc = min(max(range.location, 0), nsLen)
            let clampedLen = min(max(range.length, 0), nsLen - clampedLoc)
            safeRange = NSRange(location: clampedLoc, length: clampedLen)
        }
        var textToInsert = rawText
        if ensureNewline,
           safeRange.location > 0,
           !textToInsert.hasPrefix("\n"),
           nsString.character(at: safeRange.location - 1) != 0x0A {
            textToInsert = "\n" + textToInsert
        }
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
