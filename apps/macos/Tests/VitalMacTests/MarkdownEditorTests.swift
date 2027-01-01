import AppKit
import CoreGraphics
import MarkdownEngine
import SwiftUI
import XCTest
@testable import VitalMac

@MainActor
final class MarkdownEditorTests: XCTestCase {

    // MARK: - Helpers

    private var hasWindowServer: Bool {
        CGSessionCopyCurrentDictionary() != nil
    }

    private struct MountedEditor {
        let window: NSWindow
        let hosting: NSHostingView<AnyView>
        let textView: NSTextView
        let getText: () -> String
        let setExternalText: (String) -> Void
    }

    private func findTextView(in root: NSView) -> NSTextView? {
        if let tv = root as? NSTextView { return tv }
        for child in root.subviews {
            if let found = findTextView(in: child) { return found }
        }
        return nil
    }

    private func mountEditor(
        initialText: String,
        documentId: String = "test-doc",
        rawSourceMode: Bool = false,
        bus: MarkdownEditorBus = .default,
        onPasteImage: ((NSPasteboard) -> String?)? = nil,
        onLinkClick: ((String, NSEvent.ModifierFlags) -> Void)? = nil
    ) -> MountedEditor? {
        _ = NSApplication.shared
        var boxText = initialText
        let binding = Binding<String>(
            get: { boxText },
            set: { boxText = $0 }
        )
        let services = MarkdownEditorServices(
            wikiLinks: VitalWikiLinkResolver(),
            images: NoOpEmbeddedImageProvider(),
            syntaxHighlighter: VitalPlainCodeHighlighter(),
            latex: NoOpLatexRenderer(),
            bus: bus
        )
        let config = VitalMarkdownEditor.makeConfiguration(
            rawSourceMode: rawSourceMode,
            fitsContent: false,
            services: services
        )
        let makeRootView: () -> AnyView = {
            AnyView(
                NativeTextViewWrapper(
                    text: binding,
                    configuration: config,
                    fontName: "SF Pro",
                    fontSize: 14,
                    documentId: documentId,
                    isEditable: true,
                    onPasteImage: onPasteImage,
                    onLinkClick: onLinkClick,
                    placeholder: NSAttributedString(string: "输入备注…")
                )
                .frame(width: 460, height: 300)
            )
        }
        let hosting = NSHostingView(rootView: makeRootView())
        hosting.frame = NSRect(x: 0, y: 0, width: 460, height: 300)
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 460, height: 300),
            styleMask: [.titled],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        window.contentView = hosting
        window.displayIfNeeded()
        hosting.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        guard let tv = findTextView(in: hosting) else {
            XCTFail("Failed to find NSTextView inside NativeTextViewWrapper")
            window.close()
            return nil
        }
        window.makeFirstResponder(tv)
        return MountedEditor(
            window: window,
            hosting: hosting,
            textView: tv,
            getText: { boxText },
            setExternalText: { next in
                boxText = next
                hosting.rootView = makeRootView()
                window.displayIfNeeded()
                hosting.layoutSubtreeIfNeeded()
            }
        )
    }

    // MARK: - Tests

    func testVitalWikiLinkResolverLosslessStorageAndImageCacheKeys() {
        let resolver = VitalWikiLinkResolver()
        let taskUUID = "123e4567-e89b-12d3-a456-426614174000"
        let inboxUUID = "987e6543-e21b-12d3-a456-426614174999"

        let taskRes = resolver.resolve(displayName: "task:\(taskUUID)", range: NSRange(location: 0, length: 41))
        XCTAssertEqual(taskRes, WikiLinkResolution(id: "", exists: true))

        let inboxRes = resolver.resolve(displayName: "inbox:\(inboxUUID)", range: NSRange(location: 0, length: 42))
        XCTAssertEqual(inboxRes, WikiLinkResolution(id: "", exists: true))

        XCTAssertNil(resolver.resolve(displayName: "random-note", range: NSRange(location: 0, length: 11)))

        // Lossless roundtrip through WikiLinkService: no `|id` suffix may ever be injected.
        let source = "关联任务 [[task:\(taskUUID)]] 与资料 [[inbox:\(inboxUUID)]]"
        let displayState = WikiLinkService.makeDisplayState(from: source)
        XCTAssertEqual(displayState.display, source)
        let storageState = WikiLinkService.makeStorageState(
            from: displayState.display,
            existingMetadata: displayState.metadata,
            textStorage: nil
        )
        XCTAssertEqual(storageState.storage, source)

        // Image bridge cache key normalization + URL safety guard.
        let uploadKey = VitalMarkdownImageBridge.cacheKey(for: "/api/v1/uploads/\(taskUUID)")
        XCTAssertEqual(uploadKey?.key, "att:\(taskUUID)")
        XCTAssertEqual(uploadKey?.attachmentId, taskUUID)

        let httpsKey = VitalMarkdownImageBridge.cacheKey(for: "https://cdn.example.com/a.png")
        XCTAssertEqual(httpsKey?.key, "https://cdn.example.com/a.png")
        XCTAssertNil(httpsKey?.attachmentId)

        XCTAssertNil(VitalMarkdownImageBridge.cacheKey(for: "javascript:alert(1)"))
        XCTAssertNil(VitalMarkdownImageBridge.cacheKey(for: "file:///etc/passwd"))
    }

    func testIMECompositionAtEdgeOfBlockTokensDoesNotCancelOrCorruptText() async {
        guard hasWindowServer else { return }

        // 1. Exact upstream issue #244 repro #1: Chinese pinyin right after closing `$$`.
        guard let env1 = mountEditor(initialText: "$$\nx^2\n$$", documentId: "ime-latex") else { return }
        defer { env1.window.close() }
        let tv1 = env1.textView
        let delegateObj = tv1.delegate as AnyObject
        XCTAssertTrue(delegateObj.responds(to: #selector(NSTextViewDelegate.textDidChange(_:))), "Coordinator ObjC delegate methods must be linked (-ObjC)")
        XCTAssertTrue(delegateObj.responds(to: #selector(NSTextViewDelegate.textView(_:shouldChangeTextIn:replacementString:))))
        XCTAssertTrue(delegateObj.responds(to: #selector(NSTextViewDelegate.textView(_:doCommandBy:))))

        let endLoc1 = (tv1.string as NSString).length
        tv1.setSelectedRange(NSRange(location: endLoc1, length: 0))

        // First pinyin letter 'n' (when hasMarkedText() is still false entering setMarkedText!)
        tv1.setMarkedText("n", selectedRange: NSRange(location: 1, length: 0), replacementRange: NSRange(location: NSNotFound, length: 0))
        XCTAssertTrue(tv1.hasMarkedText(), "First pinyin letter right after $$ must remain marked (issue #244)")
        XCTAssertEqual(tv1.markedRange().length, 1)
        XCTAssertEqual(tv1.string, "$$\nx^2\n$$n", "Smart-input must not auto-wrap newline during IME composition")

        // Second pinyin update "ni"
        tv1.setMarkedText("ni", selectedRange: NSRange(location: 2, length: 0), replacementRange: NSRange(location: NSNotFound, length: 0))
        XCTAssertTrue(tv1.hasMarkedText())
        XCTAssertEqual(tv1.markedRange().length, 2)
        XCTAssertEqual(tv1.string, "$$\nx^2\n$$ni")

        // Commit Chinese character "你"
        tv1.insertText("你", replacementRange: NSRange(location: NSNotFound, length: 0))
        try? await Task.sleep(nanoseconds: 50_000_000)
        XCTAssertFalse(tv1.hasMarkedText())
        XCTAssertEqual(tv1.string, "$$\nx^2\n$$你", "Committed Chinese text must cleanly replace marked pinyin without leftover ASCII")
        XCTAssertEqual(env1.getText(), "$$\nx^2\n$$你", "Committed Chinese text must sync back to SwiftUI binding")

        // 2. Exact upstream issue #244 repro #2: Chinese pinyin at edge of `![[photo]]` + cancel via Esc (`setMarkedText("")`).
        guard let env2 = mountEditor(initialText: "![[photo]]", documentId: "ime-embed") else { return }
        defer { env2.window.close() }
        let tv2 = env2.textView
        tv2.setSelectedRange(NSRange(location: (tv2.string as NSString).length, length: 0))

        tv2.setMarkedText("h", selectedRange: NSRange(location: 1, length: 0), replacementRange: NSRange(location: NSNotFound, length: 0))
        XCTAssertTrue(tv2.hasMarkedText(), "First pinyin letter right after ![[photo]] must stay marked")
        XCTAssertEqual(tv2.string, "![[photo]]h")

        tv2.setMarkedText("hao", selectedRange: NSRange(location: 3, length: 0), replacementRange: NSRange(location: NSNotFound, length: 0))
        XCTAssertTrue(tv2.hasMarkedText())
        XCTAssertEqual(tv2.string, "![[photo]]hao")

        // Cancel composition (simulating Esc in Chinese IME)
        tv2.setMarkedText("", selectedRange: NSRange(location: 0, length: 0), replacementRange: NSRange(location: NSNotFound, length: 0))
        XCTAssertFalse(tv2.hasMarkedText())
        XCTAssertEqual(tv2.string, "![[photo]]", "Cancelled IME composition must leave zero stray pinyin letters")

        // Now compose & commit cleanly
        tv2.setMarkedText("hao", selectedRange: NSRange(location: 3, length: 0), replacementRange: NSRange(location: NSNotFound, length: 0))
        tv2.insertText("好", replacementRange: NSRange(location: NSNotFound, length: 0))
        try? await Task.sleep(nanoseconds: 50_000_000)
        XCTAssertEqual(tv2.string, "![[photo]]好")
        XCTAssertEqual(env2.getText(), "![[photo]]好")

        // 3. Positive control: non-IME typing still triggers smart list continuation while IME stays safe.
        guard let envList = mountEditor(initialText: "- 第一项", documentId: "ime-list") else { return }
        defer { envList.window.close() }
        let tvList = envList.textView
        tvList.setSelectedRange(NSRange(location: (tvList.string as NSString).length, length: 0))
        tvList.insertText("\n", replacementRange: NSRange(location: NSNotFound, length: 0))
        try? await Task.sleep(nanoseconds: 50_000_000)
        XCTAssertEqual(tvList.string, "- 第一项\n- ", "Regular Enter on list item must still auto-continue list")

        // Now type Chinese pinyin on the new list item without interference.
        tvList.setMarkedText("d", selectedRange: NSRange(location: 1, length: 0), replacementRange: NSRange(location: NSNotFound, length: 0))
        tvList.setMarkedText("dier", selectedRange: NSRange(location: 4, length: 0), replacementRange: NSRange(location: NSNotFound, length: 0))
        XCTAssertTrue(tvList.hasMarkedText())
        tvList.insertText("第二项", replacementRange: NSRange(location: NSNotFound, length: 0))
        try? await Task.sleep(nanoseconds: 50_000_000)
        XCTAssertEqual(tvList.string, "- 第一项\n- 第二项")
        XCTAssertEqual(envList.getText(), "- 第一项\n- 第二项")

        // 4. Marked range survival, doCommandBy yield, and updateNSView guard during active composition.
        guard let env3 = mountEditor(initialText: "# 标题 ", documentId: "ime-attrs") else { return }
        defer { env3.window.close() }
        let tv3 = env3.textView
        tv3.setSelectedRange(NSRange(location: (tv3.string as NSString).length, length: 0))

        let markedAttr = NSAttributedString(
            string: "ceshi",
            attributes: [
                .markedClauseSegment: 0,
                .underlineStyle: NSUnderlineStyle.single.rawValue,
            ]
        )
        tv3.setMarkedText(markedAttr, selectedRange: NSRange(location: 5, length: 0), replacementRange: NSRange(location: NSNotFound, length: 0))
        XCTAssertTrue(tv3.hasMarkedText())
        XCTAssertEqual(tv3.markedRange().length, 5)
        XCTAssertNotNil(tv3.markedTextAttributes)

        // doCommandBy must yield to AppKit IME candidate window while marked text is active.
        if let delegate = tv3.delegate {
            XCTAssertEqual(delegate.textView?(tv3, doCommandBy: #selector(NSResponder.insertBacktab(_:))), false)
            XCTAssertEqual(delegate.textView?(tv3, doCommandBy: #selector(NSResponder.moveUp(_:))), false)
            XCTAssertEqual(delegate.textView?(tv3, doCommandBy: #selector(NSResponder.cancelOperation(_:))), false)
        } else {
            XCTFail("Expected non-nil NSTextViewDelegate")
        }

        // Same-document SwiftUI updateNSView while composing must NOT clobber marked text.
        env3.setExternalText("# 标题 外部同步")
        XCTAssertTrue(tv3.hasMarkedText(), "Same-document updateNSView must not destroy active IME composition")
        XCTAssertEqual(tv3.string, "# 标题 ceshi")

        // Finish composition cleanly and verify binding syncs.
        tv3.insertText("测试", replacementRange: NSRange(location: NSNotFound, length: 0))
        try? await Task.sleep(nanoseconds: 50_000_000)
        XCTAssertFalse(tv3.hasMarkedText())
        XCTAssertEqual(tv3.string, "# 标题 测试")
        XCTAssertEqual(env3.getText(), "# 标题 测试")

        // 5. Upstream issue #244 repro #3: Chinese pinyin right BEFORE opening `$$`.
        guard let env4 = mountEditor(initialText: "$$\nx^2\n$$", documentId: "ime-before-latex") else { return }
        defer { env4.window.close() }
        let tv4 = env4.textView
        tv4.setSelectedRange(NSRange(location: 0, length: 0))
        tv4.setMarkedText("q", selectedRange: NSRange(location: 1, length: 0), replacementRange: NSRange(location: NSNotFound, length: 0))
        XCTAssertTrue(tv4.hasMarkedText(), "First pinyin letter before opening $$ must remain marked")
        XCTAssertEqual(tv4.string, "q$$\nx^2\n$$")
        tv4.setMarkedText("qian", selectedRange: NSRange(location: 4, length: 0), replacementRange: NSRange(location: NSNotFound, length: 0))
        tv4.insertText("前", replacementRange: NSRange(location: NSNotFound, length: 0))
        try? await Task.sleep(nanoseconds: 50_000_000)
        XCTAssertEqual(tv4.string, "前$$\nx^2\n$$")
        XCTAssertEqual(env4.getText(), "前$$\nx^2\n$$")

        // 6. Empty editor placeholder must hide on first marked pinyin letter and reappear if cancelled.
        guard let env5 = mountEditor(initialText: "", documentId: "ime-empty-placeholder") else { return }
        defer { env5.window.close() }
        let tv5 = env5.textView
        let placeholderView = tv5.subviews.first { String(describing: type(of: $0)).contains("Placeholder") }
        XCTAssertNotNil(placeholderView)
        XCTAssertEqual(placeholderView?.isHidden, false)
        tv5.setMarkedText("n", selectedRange: NSRange(location: 1, length: 0), replacementRange: NSRange(location: NSNotFound, length: 0))
        XCTAssertEqual(placeholderView?.isHidden, true, "Placeholder must hide immediately when IME composition begins on empty editor")
        tv5.setMarkedText("", selectedRange: NSRange(location: 0, length: 0), replacementRange: NSRange(location: NSNotFound, length: 0))
        XCTAssertEqual(placeholderView?.isHidden, false, "Placeholder must reappear when IME composition cancels back to empty")

        // 7. Chinese pinyin inside bold emphasis `**粗体**` must compose and sync cleanly.
        guard let env6 = mountEditor(initialText: "**粗体**", documentId: "ime-bold") else { return }
        defer { env6.window.close() }
        let tv6 = env6.textView
        tv6.setSelectedRange(NSRange(location: 4, length: 0))
        tv6.setMarkedText("zi", selectedRange: NSRange(location: 2, length: 0), replacementRange: NSRange(location: NSNotFound, length: 0))
        XCTAssertTrue(tv6.hasMarkedText())
        tv6.insertText("字", replacementRange: NSRange(location: NSNotFound, length: 0))
        try? await Task.sleep(nanoseconds: 50_000_000)
        XCTAssertEqual(tv6.string, "**粗体字**")
        XCTAssertEqual(env6.getText(), "**粗体字**")
    }

    func testScopedFormatBusIsolatesEditorsAndAppliesBold() {
        guard hasWindowServer else { return }

        let scopeA = VitalMarkdownBusScope()
        let scopeB = VitalMarkdownBusScope()
        XCTAssertNotEqual(scopeA.bus.applyBoldRequest, scopeB.bus.applyBoldRequest)

        guard let envA = mountEditor(initialText: "hello world", documentId: "bus-a", bus: scopeA.bus),
              let envB = mountEditor(initialText: "keep untouched", documentId: "bus-b", bus: scopeB.bus) else {
            return
        }
        defer {
            envA.window.close()
            envB.window.close()
        }

        envA.textView.setSelectedRange(NSRange(location: 0, length: 5))
        envB.textView.setSelectedRange(NSRange(location: 0, length: 4))

        scopeA.post(scopeA.bus.applyBoldRequest)
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))

        XCTAssertEqual(envA.textView.string, "**hello** world")
        XCTAssertEqual(envB.textView.string, "keep untouched", "Scoped bus must never cross-fire into another editor")
    }

    func testIMEUnmarkTextAndSyncWritebackAndEscClear() {
        guard hasWindowServer else { return }

        // 1. P0 #1: unmarkText() commits marked ASCII ("vital") directly into SwiftUI @Binding synchronously.
        guard let env1 = mountEditor(initialText: "hello ", documentId: "ime-unmark-ascii") else { return }
        defer { env1.window.close() }
        let tv1 = env1.textView
        tv1.setSelectedRange(NSRange(location: (tv1.string as NSString).length, length: 0))
        tv1.setMarkedText("vital", selectedRange: NSRange(location: 5, length: 0), replacementRange: NSRange(location: NSNotFound, length: 0))
        XCTAssertTrue(tv1.hasMarkedText())
        XCTAssertEqual(tv1.string, "hello vital")
        XCTAssertEqual(env1.getText(), "hello ", "Marked text must not flush into binding before commit")

        tv1.unmarkText()
        XCTAssertFalse(tv1.hasMarkedText())
        XCTAssertEqual(tv1.string, "hello vital")
        XCTAssertEqual(env1.getText(), "hello vital", "unmarkText() must synchronously commit marked ASCII into SwiftUI binding")

        // 2. P0 #2: Synchronous writeback (no sleep) AND rapid A -> B -> A edit leaves binding == A.
        guard let env2 = mountEditor(initialText: "A", documentId: "sync-aba") else { return }
        defer { env2.window.close() }
        let tv2 = env2.textView
        tv2.setSelectedRange(NSRange(location: 0, length: 1))
        tv2.insertText("B", replacementRange: NSRange(location: NSNotFound, length: 0))
        XCTAssertEqual(tv2.string, "B")
        XCTAssertEqual(env2.getText(), "B", "Binding writeback must happen synchronously without sleep")

        tv2.setSelectedRange(NSRange(location: 0, length: 1))
        tv2.insertText("A", replacementRange: NSRange(location: NSNotFound, length: 0))
        XCTAssertEqual(tv2.string, "A")
        XCTAssertEqual(env2.getText(), "A", "Rapid A -> B -> A edit must leave binding == A synchronously")
        RunLoop.main.run(until: Date().addingTimeInterval(0.03))
        XCTAssertEqual(env2.getText(), "A", "No stale async writeback may revert binding back to B")

        // 3. P1 #6: Esc cancel (setMarkedText("")) clears pendingEditedRange so moving caret into **bold** reveals syntax immediately.
        guard let env3 = mountEditor(initialText: "**bold** tail", documentId: "ime-esc-clear") else { return }
        defer { env3.window.close() }
        let tv3 = env3.textView
        let endLoc3 = (tv3.string as NSString).length
        tv3.setSelectedRange(NSRange(location: endLoc3, length: 0))
        let initialMarkerFont = tv3.textStorage?.attribute(.font, at: 0, effectiveRange: nil) as? NSFont
        XCTAssertNotNil(initialMarkerFont)
        XCTAssertLessThan(initialMarkerFont?.pointSize ?? 14, 4, "Opening ** markers should be collapsed when caret is outside")

        tv3.setMarkedText("ni", selectedRange: NSRange(location: 2, length: 0), replacementRange: NSRange(location: NSNotFound, length: 0))
        XCTAssertTrue(tv3.hasMarkedText())
        tv3.setMarkedText("", selectedRange: NSRange(location: 0, length: 0), replacementRange: NSRange(location: NSNotFound, length: 0))
        XCTAssertFalse(tv3.hasMarkedText())

        // Without typing any non-IME char, click/move caret directly into **bold**.
        tv3.setSelectedRange(NSRange(location: 4, length: 0))
        let revealedMarkerFont = tv3.textStorage?.attribute(.font, at: 0, effectiveRange: nil) as? NSFont
        XCTAssertGreaterThanOrEqual(revealedMarkerFont?.pointSize ?? 0, 10, "After Esc IME cancel, moving caret into **bold** must immediately reveal syntax")

        tv3.setSelectedRange(NSRange(location: endLoc3, length: 0))
        let recollapsedMarkerFont = tv3.textStorage?.attribute(.font, at: 0, effectiveRange: nil) as? NSFont
        XCTAssertLessThan(recollapsedMarkerFont?.pointSize ?? 14, 4, "Moving caret back out of **bold** must collapse markers again")

        // 4. P1 #8: ⌘↵ performKeyEquivalent returns true (swallowed) while tv.hasMarkedText() is true.
        guard let env4 = mountEditor(initialText: "note", documentId: "ime-cmd-return") else { return }
        defer { env4.window.close() }
        let tv4 = env4.textView
        env4.window.makeFirstResponder(tv4)
        tv4.setSelectedRange(NSRange(location: (tv4.string as NSString).length, length: 0))
        tv4.setMarkedText("ceshi", selectedRange: NSRange(location: 5, length: 0), replacementRange: NSRange(location: NSNotFound, length: 0))
        XCTAssertTrue(tv4.hasMarkedText())
        guard let cmdReturnEvent = NSEvent.keyEvent(
            with: .keyDown,
            location: .zero,
            modifierFlags: .command,
            timestamp: 0,
            windowNumber: env4.window.windowNumber,
            context: nil,
            characters: "\r",
            charactersIgnoringModifiers: "\r",
            isARepeat: false,
            keyCode: 36
        ) else {
            XCTFail("Failed to synthesize ⌘↵ NSEvent")
            return
        }
        XCTAssertTrue(tv4.performKeyEquivalent(with: cmdReturnEvent), "⌘↵ must be swallowed while IME marked text is active")
        tv4.unmarkText()
        XCTAssertFalse(tv4.hasMarkedText())
        XCTAssertFalse(tv4.performKeyEquivalent(with: cmdReturnEvent), "⌘↵ should pass through once IME composition ends")
    }

    func testFormattingToggleOffUTF16AndCaretInsertAndLinkRouting() async {
        // P2 #11: Verify process-wide MarkdownEngine cache purge executes cleanly (even headless).
        MarkdownEngineCaches.clearAll()

        guard hasWindowServer else { return }

        let prefix = "plus.aimo.vital.test.v9.\(UUID().uuidString)."
        let bus = MarkdownEditorBus(
            applyHeadingRequest: Notification.Name(prefix + "heading"),
            applyUnorderedListRequest: Notification.Name(prefix + "ul"),
            applyInsertTextRequest: Notification.Name(prefix + "insertText")
        )

        // 1. P2 #15: applyHeadingRequest (level: 2) toggles ON and OFF cleanly with Emoji UTF-16 surrogate pair.
        guard let envHeading = mountEditor(initialText: "🎉 标题", documentId: "fmt-heading-utf16", bus: bus) else { return }
        defer { envHeading.window.close() }
        let tvHeading = envHeading.textView
        tvHeading.setSelectedRange(NSRange(location: 0, length: 0))

        NotificationCenter.default.post(name: bus.applyHeadingRequest!, object: nil, userInfo: ["level": 2])
        XCTAssertEqual(tvHeading.string, "## 🎉 标题")
        XCTAssertEqual(envHeading.getText(), "## 🎉 标题")
        XCTAssertEqual(tvHeading.selectedRange(), NSRange(location: 3, length: ("🎉 标题" as NSString).length))

        NotificationCenter.default.post(name: bus.applyHeadingRequest!, object: nil, userInfo: ["level": 2])
        XCTAssertEqual(tvHeading.string, "🎉 标题", "Second H2 request must toggle heading OFF cleanly with Emoji UTF-16")
        XCTAssertEqual(envHeading.getText(), "🎉 标题")
        XCTAssertEqual(tvHeading.selectedRange(), NSRange(location: 0, length: ("🎉 标题" as NSString).length))

        // 2. P2 #15: applyUnorderedListRequest toggles ON and OFF cleanly with Emoji UTF-16 surrogate pair.
        guard let envList = mountEditor(initialText: "🎉 条目", documentId: "fmt-ul-utf16", bus: bus) else { return }
        defer { envList.window.close() }
        let tvList = envList.textView
        tvList.setSelectedRange(NSRange(location: 0, length: 0))

        NotificationCenter.default.post(name: bus.applyUnorderedListRequest!, object: nil)
        XCTAssertEqual(tvList.string, "- 🎉 条目")
        XCTAssertEqual(envList.getText(), "- 🎉 条目")
        XCTAssertEqual(tvList.selectedRange(), NSRange(location: 2, length: ("🎉 条目" as NSString).length))

        NotificationCenter.default.post(name: bus.applyUnorderedListRequest!, object: nil)
        XCTAssertEqual(tvList.string, "🎉 条目", "Second unordered list request must toggle OFF cleanly with Emoji UTF-16")
        XCTAssertEqual(envList.getText(), "🎉 条目")
        XCTAssertEqual(tvList.selectedRange(), NSRange(location: 0, length: ("🎉 条目" as NSString).length))

        // 3. Caret insertion via applyInsertTextRequest inserts entity token at exact caret location.
        guard let envInsert = mountEditor(initialText: "前缀后缀", documentId: "fmt-caret-insert", bus: bus) else { return }
        defer { envInsert.window.close() }
        let tvInsert = envInsert.textView
        let citation = "[[task:123e4567-e89b-12d3-a456-426614174000]]"
        tvInsert.setSelectedRange(NSRange(location: 2, length: 0))
        NotificationCenter.default.post(name: bus.applyInsertTextRequest!, object: nil, userInfo: ["text": citation])
        XCTAssertEqual(tvInsert.string, "前缀\(citation)后缀")
        XCTAssertEqual(envInsert.getText(), "前缀\(citation)后缀")
        XCTAssertEqual(tvInsert.selectedRange(), NSRange(location: 2 + (citation as NSString).length, length: 0))

        // 4. P1 #2: MarkdownASTStyler keeps /api/v1/uploads/<uuid> and mailto: intact and routes standard [doc](/api/v1/uploads/...) click to onLinkClick.
        let uploadPath = "/api/v1/uploads/123e4567-e89b-12d3-a456-426614174000"
        let mailtoURL = "mailto:test@example.com"
        let linkDoc = "[doc](\(uploadPath)) [mail](\(mailtoURL))\nend"
        var clickedLinks: [String] = []
        guard let envLink = mountEditor(
            initialText: linkDoc,
            documentId: "fmt-link-routing",
            onLinkClick: { target, _ in
                clickedLinks.append(target)
            }
        ) else { return }
        defer { envLink.window.close() }
        let tvLink = envLink.textView
        tvLink.setSelectedRange(NSRange(location: (tvLink.string as NSString).length, length: 0))
        try? await Task.sleep(nanoseconds: 50_000_000)

        let nsLinkDoc = tvLink.string as NSString
        let docRange = nsLinkDoc.range(of: "doc")
        let mailRange = nsLinkDoc.range(of: "mail")
        XCTAssertNotEqual(docRange.location, NSNotFound)
        XCTAssertNotEqual(mailRange.location, NSNotFound)

        let docLinkAttr = tvLink.textStorage?.attribute(.link, at: docRange.location + 1, effectiveRange: nil)
        let docLinkStr = (docLinkAttr as? URL)?.absoluteString ?? (docLinkAttr as? String)
        XCTAssertEqual(docLinkStr, uploadPath, "Relative /api/v1/uploads/<uuid> link must stay intact (not rewritten to https:///...)")

        let mailLinkAttr = tvLink.textStorage?.attribute(.link, at: mailRange.location + 1, effectiveRange: nil)
        let mailLinkStr = (mailLinkAttr as? URL)?.absoluteString ?? (mailLinkAttr as? String)
        XCTAssertEqual(mailLinkStr, mailtoURL, "mailto: link must stay intact (not rewritten to https://mailto:...)")

        if let linkValue = docLinkAttr, let delegate = tvLink.delegate {
            let handled = delegate.textView?(tvLink, clickedOnLink: linkValue, at: docRange.location + 1)
            XCTAssertEqual(handled, true, "Clicking [doc](/api/v1/uploads/...) must be handled by coordinator")
            try? await Task.sleep(nanoseconds: 50_000_000)
            XCTAssertEqual(clickedLinks, [uploadPath], "Clicking [doc](/api/v1/uploads/...) must route exact path to onLinkClick")
        } else {
            XCTFail("Expected .link attribute and NSTextViewDelegate on [doc](/api/v1/uploads/...)")
        }

        // Verify cache purge executes cleanly even after editors have styled documents.
        MarkdownEngineCaches.clearAll()
    }

    func testV10CodeBlockEntityFilterAndImageCacheGenerationGuard() {
        // 1. P2-19: VitalWikiLinkResolver.extractEntities skips fenced code blocks & inline code spans
        let tReal = "123e4567-e89b-12d3-a456-426614174001"
        let tInline = "123e4567-e89b-12d3-a456-426614174002"
        let tFenceBacktick = "123e4567-e89b-12d3-a456-426614174003"
        let tFenceTilde = "123e4567-e89b-12d3-a456-426614174004"
        let iReal = "123e4567-e89b-12d3-a456-426614174005"
        let doc = """
        正文引用 [[task:\(tReal)]] 与行内代码 `[[task:\(tInline)]]` 以及双反引号 ``[[task:\(tInline)]]``

        ```markdown
        示例代码块 [[task:\(tFenceBacktick)]]
        ```

        ~~~text
        波浪线代码块 [[task:\(tFenceTilde)]]
        ~~~

        尾部有效引用 [[inbox:\(iReal)]]
        """
        let extracted = VitalWikiLinkResolver.extractEntities(from: doc)
        XCTAssertEqual(extracted.map(\.key), ["task:\(tReal)", "inbox:\(iReal)"])

        // 2. P1-11: RemoteImageCache generation guard rejects stale writes after clear()
        let key = "test-gen-guard-\(UUID().uuidString)"
        let dummy = NSImage(size: NSSize(width: 8, height: 8))
        let staleGen = RemoteImageCache.shared.currentGeneration()
        RemoteImageCache.shared.clear()
        let freshGen = RemoteImageCache.shared.currentGeneration()
        XCTAssertGreaterThan(freshGen, staleGen)

        let staleStored = RemoteImageCache.shared.store(dummy, for: key, expectedGeneration: staleGen)
        XCTAssertFalse(staleStored, "Stale generation write after clear() must be rejected")
        XCTAssertNil(RemoteImageCache.shared.cachedImageSync(for: key))

        let freshStored = RemoteImageCache.shared.store(dummy, for: key, expectedGeneration: freshGen)
        XCTAssertTrue(freshStored)
        XCTAssertNotNil(RemoteImageCache.shared.cachedImageSync(for: key))
        RemoteImageCache.shared.clear()

        // 3. P0-1: VitalMarkdownImageBridge resets pinned count on document change
        let bridge = VitalMarkdownImageBridge()
        XCTAssertEqual(bridge.pinnedCount, 0)
        bridge.resetForDocumentChange(to: "doc-a")
        bridge.resetForDocumentChange(to: "doc-b")
        XCTAssertEqual(bridge.pinnedCount, 0)
    }

    func testV10TaskListLinkFallbackFindReplaceAndUntouchedInsert() async {
        guard hasWindowServer else { return }

        let prefix = "plus.aimo.vital.test.v10.\(UUID().uuidString)."
        var bus = MarkdownEditorBus(
            applyLinkRequest: Notification.Name(prefix + "link"),
            applyInsertTextRequest: Notification.Name(prefix + "insertText"),
            findQuery: Notification.Name(prefix + "findQuery"),
            findResults: Notification.Name(prefix + "findResults"),
            replaceCurrent: Notification.Name(prefix + "replaceCurrent")
        )
        bus.applyTaskListRequest = Notification.Name(prefix + "taskList")
        bus.selectionFormattingDidChange = Notification.Name(prefix + "fmtState")

        // 1. P2-20 / UX-2: Task list toggle ON & OFF + selectionFormattingDidChange payload
        var lastTaskListState: Bool? = nil
        let fmtObserver = NotificationCenter.default.addObserver(
            forName: bus.selectionFormattingDidChange!,
            object: nil,
            queue: .main
        ) { note in
            if let v = note.userInfo?["isTaskList"] as? Bool {
                lastTaskListState = v
            }
        }
        defer { NotificationCenter.default.removeObserver(fmtObserver) }

        guard let envTask = mountEditor(initialText: "买咖啡", documentId: "v10-tasklist", bus: bus) else { return }
        defer { envTask.window.close() }
        envTask.textView.setSelectedRange(NSRange(location: 0, length: 0))
        NotificationCenter.default.post(name: bus.applyTaskListRequest!, object: nil)
        XCTAssertEqual(envTask.textView.string, "- [ ] 买咖啡")
        XCTAssertEqual(lastTaskListState, true)

        NotificationCenter.default.post(name: bus.applyTaskListRequest!, object: nil)
        XCTAssertEqual(envTask.textView.string, "买咖啡")
        XCTAssertEqual(lastTaskListState, false)

        // 2. P1-14: Link insertion with empty selection falls back to URL (never `[](url)`) and supports explicit title
        guard let envLink = mountEditor(initialText: "", documentId: "v10-link", bus: bus) else { return }
        defer { envLink.window.close() }
        NotificationCenter.default.post(name: bus.applyLinkRequest!, object: nil, userInfo: ["url": "https://example.com"])
        XCTAssertEqual(envLink.textView.string, "[https://example.com](https://example.com)")

        envLink.textView.string = ""
        envLink.textView.setSelectedRange(NSRange(location: 0, length: 0))
        NotificationCenter.default.post(
            name: bus.applyLinkRequest!,
            object: nil,
            userInfo: ["url": "https://example.com", "title": "示例文档"]
        )
        XCTAssertEqual(envLink.textView.string, "[示例文档](https://example.com)")

        // 3. P2-16: replaceCurrent advances past replacement when replacement contains query + emits currentIndex
        var lastFindCount = -1
        var lastFindIndex = -1
        let findObserver = NotificationCenter.default.addObserver(
            forName: bus.findResults!,
            object: nil,
            queue: .main
        ) { note in
            if let c = note.userInfo?["count"] as? Int { lastFindCount = c }
            if let idx = note.userInfo?["currentIndex"] as? Int { lastFindIndex = idx }
        }
        defer { NotificationCenter.default.removeObserver(findObserver) }

        guard let envFind = mountEditor(initialText: "foo and foo", documentId: "v10-find", bus: bus) else { return }
        defer { envFind.window.close() }
        NotificationCenter.default.post(
            name: bus.replaceCurrent!,
            object: nil,
            userInfo: ["query": "foo", "replacement": "foobar", "currentIndex": 0]
        )
        XCTAssertEqual(envFind.textView.string, "foobar and foo")
        XCTAssertEqual(lastFindCount, 2)
        XCTAssertEqual(lastFindIndex, 1, "replaceCurrent must advance past replacement to avoid infinite loop")

        // 4. P2-18: appendIfUntouched + ensureNewline appends to end on unfocused {0, 0} editor
        guard let envCite = mountEditor(initialText: "# 周报标题", documentId: "v10-cite", bus: bus) else { return }
        defer { envCite.window.close() }
        envCite.window.makeFirstResponder(nil)
        envCite.textView.setSelectedRange(NSRange(location: 0, length: 0))
        let cite = "[[task:123e4567-e89b-12d3-a456-426614174000]]"
        NotificationCenter.default.post(
            name: bus.applyInsertTextRequest!,
            object: nil,
            userInfo: ["text": cite, "appendIfUntouched": true, "ensureNewline": true, "stealFocus": false]
        )
        XCTAssertEqual(envCite.textView.string, "# 周报标题\n\(cite)")

        // 5. P1-3: onPasteImage returning "" stops default paste fallback
        var pasteCalled = false
        guard let envPaste = mountEditor(
            initialText: "keep",
            documentId: "v10-paste",
            bus: bus,
            onPasteImage: { _ in
                pasteCalled = true
                return ""
            }
        ) else { return }
        defer { envPaste.window.close() }
        let pb = NSPasteboard.general
        let savedPbString = pb.string(forType: .string)
        pb.clearContents()
        pb.setString("SHOULD_NOT_FALLTHROUGH", forType: .string)
        defer {
            pb.clearContents()
            if let savedPbString { pb.setString(savedPbString, forType: .string) }
        }
        envPaste.textView.setSelectedRange(NSRange(location: 4, length: 0))
        envPaste.textView.paste(nil)
        XCTAssertTrue(pasteCalled)
        XCTAssertEqual(envPaste.textView.string, "keep", "Returning \"\" from onPasteImage must stop default paste")
    }

    func testV11ListBlockquoteMultiLineTogglesAndRegistryScoping() async {
        // 1. P2-14: VitalMarkdownImageBridge does not double-bump revision on switchDocument + resetForDocumentChange
        let bridge = VitalMarkdownImageBridge()
        _ = bridge.makeProvider(documentId: "doc-a", resolveUploadURL: nil)
        _ = bridge.makeProvider(documentId: "doc-b", resolveUploadURL: nil)
        let revBeforeReset = bridge.revision
        bridge.resetForDocumentChange(to: "doc-b")
        XCTAssertEqual(bridge.revision, revBeforeReset, "Switching in makeProvider followed by resetForDocumentChange(to: sameDoc) must not double-bump revision")

        // 2. P1-4: VitalMarkdownEditorRegistry multi-editor scope isolation
        let scopeA = UUID()
        let scopeB = UUID()
        defer {
            VitalMarkdownEditorRegistry.unregister(scopeId: scopeA)
            VitalMarkdownEditorRegistry.unregister(scopeId: scopeB)
        }
        VitalMarkdownEditorRegistry.setFindBarOpen(true, scopeId: scopeA)
        VitalMarkdownEditorRegistry.setFindBarOpen(true, scopeId: scopeB)
        XCTAssertEqual(VitalMarkdownEditorRegistry.activeFindScopeId, scopeB)

        VitalMarkdownEditorRegistry.setFindFieldFocused(true, scopeId: scopeA)
        XCTAssertEqual(VitalMarkdownEditorRegistry.activeFindScopeId, scopeA)
        VitalMarkdownEditorRegistry.setFindFieldFocused(false, scopeId: scopeA)

        guard hasWindowServer else { return }

        // Drawer title field holding focus must NOT let background Find bar steal Esc
        let probeWindow = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 320, height: 120),
            styleMask: [.titled],
            backing: .buffered,
            defer: false
        )
        probeWindow.isReleasedWhenClosed = false
        let titleField = NSTextField(frame: NSRect(x: 10, y: 10, width: 200, height: 24))
        probeWindow.contentView?.addSubview(titleField)
        probeWindow.makeFirstResponder(titleField)
        XCTAssertNil(
            VitalMarkdownEditorRegistry.shouldEscapeCloseFindBar(in: probeWindow),
            "Background Find bar must not steal Esc when a non-Find text field holds focus"
        )
        VitalMarkdownEditorRegistry.setFindFieldFocused(true, scopeId: scopeB)
        XCTAssertEqual(VitalMarkdownEditorRegistry.shouldEscapeCloseFindBar(in: probeWindow), scopeB)
        VitalMarkdownEditorRegistry.setFindFieldFocused(false, scopeId: scopeB)
        probeWindow.close()

        // 3. P1-5 & P1-7: Regex-based, multi-line UL / OL / Task / Blockquote toggles
        let prefix = "plus.aimo.vital.test.v11.\(UUID().uuidString)."
        var bus = MarkdownEditorBus(
            applyBlockquoteRequest: Notification.Name(prefix + "bq"),
            applyUnorderedListRequest: Notification.Name(prefix + "ul"),
            applyOrderedListRequest: Notification.Name(prefix + "ol"),
            replaceAll: Notification.Name(prefix + "replaceAll")
        )
        bus.applyTaskListRequest = Notification.Name(prefix + "tl")

        // 3a. Task list -> UL cleanly replaces `- [ ] ` with `- ` (never leaves `[ ] `)
        guard let envUL = mountEditor(initialText: "- [ ] Buy milk", documentId: "v11-ul-from-task", bus: bus) else { return }
        defer { envUL.window.close() }
        envUL.textView.setSelectedRange(NSRange(location: 6, length: 0))
        NotificationCenter.default.post(name: bus.applyUnorderedListRequest!, object: nil)
        XCTAssertEqual(envUL.textView.string, "- Buy milk")

        // 3b. `2. second` + OL toggles OFF (never produces `1. 2. second`)
        guard let envOL = mountEditor(initialText: "2. second", documentId: "v11-ol-off", bus: bus) else { return }
        defer { envOL.window.close() }
        envOL.textView.setSelectedRange(NSRange(location: 4, length: 0))
        NotificationCenter.default.post(name: bus.applyOrderedListRequest!, object: nil)
        XCTAssertEqual(envOL.textView.string, "second")

        // 3c. Multi-line OL skips blank line and numbers 1., 2. sequentially
        guard let envMultiOL = mountEditor(initialText: "alpha\n\nbeta", documentId: "v11-multi-ol", bus: bus) else { return }
        defer { envMultiOL.window.close() }
        envMultiOL.textView.setSelectedRange(NSRange(location: 0, length: (envMultiOL.textView.string as NSString).length))
        NotificationCenter.default.post(name: bus.applyOrderedListRequest!, object: nil)
        XCTAssertEqual(envMultiOL.textView.string, "1. alpha\n\n2. beta")

        // 3d. Indented blockquote toggles OFF cleanly preserving indent
        guard let envBQ = mountEditor(initialText: "  > quote", documentId: "v11-bq-indent", bus: bus) else { return }
        defer { envBQ.window.close() }
        envBQ.textView.setSelectedRange(NSRange(location: 4, length: 0))
        NotificationCenter.default.post(name: bus.applyBlockquoteRequest!, object: nil)
        XCTAssertEqual(envBQ.textView.string, "  quote")

        // 3e. Multi-line 4-line task list toggle OFF updates all 4 lines cleanly without AppKit range exception
        guard let envMultiTL = mountEditor(initialText: "- [ ] a\n- [ ] b\n- [ ] c\n- [ ] d", documentId: "v11-multi-tl", bus: bus) else { return }
        defer { envMultiTL.window.close() }
        envMultiTL.textView.setSelectedRange(NSRange(location: 0, length: (envMultiTL.textView.string as NSString).length))
        NotificationCenter.default.post(name: bus.applyTaskListRequest!, object: nil)
        XCTAssertEqual(envMultiTL.textView.string, "a\nb\nc\nd")

        // 3f. Multi-match Replace All with shorter replacement must not throw NSInvalidArgumentException
        guard let envReplaceAll = mountEditor(initialText: "TODO 1\nTODO 2\nTODO 3\nTODO 4", documentId: "v11-replace-all", bus: bus) else { return }
        defer { envReplaceAll.window.close() }
        NotificationCenter.default.post(
            name: bus.replaceAll!,
            object: nil,
            userInfo: ["query": "TODO", "replacement": "OK"]
        )
        XCTAssertEqual(envReplaceAll.textView.string, "OK 1\nOK 2\nOK 3\nOK 4")
    }
}
