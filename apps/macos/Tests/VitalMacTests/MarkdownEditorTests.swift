import AppKit
import MarkdownEngine
import SwiftUI
import XCTest
@testable import VitalMac

@MainActor
final class MarkdownEditorTests: XCTestCase {

    // MARK: - Helpers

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
        bus: MarkdownEditorBus = .default
    ) -> (window: NSWindow, hosting: NSHostingView<AnyView>, textView: NSTextView, getText: () -> String, setExternalText: (String) -> Void) {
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
        window.contentView = hosting
        hosting.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        guard let tv = findTextView(in: hosting) else {
            fatalError("Failed to find NSTextView inside NativeTextViewWrapper")
        }
        window.makeFirstResponder(tv)
        return (
            window: window,
            hosting: hosting,
            textView: tv,
            getText: { boxText },
            setExternalText: { next in
                boxText = next
                hosting.rootView = makeRootView()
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
        // 1. Exact upstream issue #244 repro #1: Chinese pinyin right after closing `$$`.
        let env1 = mountEditor(initialText: "$$\nx^2\n$$", documentId: "ime-latex")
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
        let env2 = mountEditor(initialText: "![[photo]]", documentId: "ime-embed")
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
        let envList = mountEditor(initialText: "- 第一项", documentId: "ime-list")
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
        let env3 = mountEditor(initialText: "# 标题 ", documentId: "ime-attrs")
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
        let env4 = mountEditor(initialText: "$$\nx^2\n$$", documentId: "ime-before-latex")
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
        let env5 = mountEditor(initialText: "", documentId: "ime-empty-placeholder")
        let tv5 = env5.textView
        let placeholderView = tv5.subviews.first { String(describing: type(of: $0)).contains("Placeholder") }
        XCTAssertNotNil(placeholderView)
        XCTAssertEqual(placeholderView?.isHidden, false)
        tv5.setMarkedText("n", selectedRange: NSRange(location: 1, length: 0), replacementRange: NSRange(location: NSNotFound, length: 0))
        XCTAssertEqual(placeholderView?.isHidden, true, "Placeholder must hide immediately when IME composition begins on empty editor")
        tv5.setMarkedText("", selectedRange: NSRange(location: 0, length: 0), replacementRange: NSRange(location: NSNotFound, length: 0))
        XCTAssertEqual(placeholderView?.isHidden, false, "Placeholder must reappear when IME composition cancels back to empty")

        // 7. Chinese pinyin inside bold emphasis `**粗体**` must compose and sync cleanly.
        let env6 = mountEditor(initialText: "**粗体**", documentId: "ime-bold")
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
        let scopeA = VitalMarkdownBusScope()
        let scopeB = VitalMarkdownBusScope()
        XCTAssertNotEqual(scopeA.bus.applyBoldRequest, scopeB.bus.applyBoldRequest)

        let envA = mountEditor(initialText: "hello world", documentId: "bus-a", bus: scopeA.bus)
        let envB = mountEditor(initialText: "keep untouched", documentId: "bus-b", bus: scopeB.bus)

        envA.textView.setSelectedRange(NSRange(location: 0, length: 5))
        envB.textView.setSelectedRange(NSRange(location: 0, length: 4))

        scopeA.post(scopeA.bus.applyBoldRequest)
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))

        XCTAssertEqual(envA.textView.string, "**hello** world")
        XCTAssertEqual(envB.textView.string, "keep untouched", "Scoped bus must never cross-fire into another editor")
    }
}
