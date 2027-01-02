import AppKit
import Foundation
import XCTest
@testable import MarkdownEngine
@testable import VitalMac

private final class CountingEmbeddedImageProvider: EmbeddedImageProvider, @unchecked Sendable {
    private let lock = NSLock()
    private var _callCount = 0

    var callCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return _callCount
    }

    func image(for reference: EmbeddedImageRequest) -> NSImage? {
        lock.lock()
        _callCount += 1
        lock.unlock()
        return NSImage(size: NSSize(width: 16, height: 16))
    }

    func fingerprint() -> AnyHashable {
        "counting-provider-v1"
    }
}

@MainActor
final class MarkdownEngineHardeningTests: XCTestCase {

    // MARK: - Helpers

    private func snapshotPasteboard(_ pb: NSPasteboard) -> [[(NSPasteboard.PasteboardType, Data)]] {
        (pb.pasteboardItems ?? []).map { item in
            item.types.compactMap { type in
                guard let data = item.data(forType: type) else { return nil }
                return (type, data)
            }
        }
    }

    private func restorePasteboard(_ pb: NSPasteboard, snapshot: [[(NSPasteboard.PasteboardType, Data)]]) {
        pb.clearContents()
        guard !snapshot.isEmpty else { return }
        let items: [NSPasteboardItem] = snapshot.compactMap { entries in
            guard !entries.isEmpty else { return nil }
            let item = NSPasteboardItem()
            for (type, data) in entries {
                item.setData(data, forType: type)
            }
            return item
        }
        if !items.isEmpty {
            pb.writeObjects(items)
        }
    }

    // MARK: - MarkdownHTMLRenderer Sanitization

    func testMarkdownHTMLRendererSanitizesUnsafeSchemesAndPreservesSafeURLs() {
        let uploadPath = "/api/v1/uploads/123e4567-e89b-12d3-a456-426614174000"
        let unsafeMarkdown = """
        [js](javascript:alert(1))

        [local](file:///etc/passwd)

        [share](smb://10.0.0.1/share)

        [payload](data:text/html,<script>alert(1)</script>)

        ![jsimg](javascript:alert(1))

        ![fileimg](file:///etc/passwd)

        ![smbimg](smb://10.0.0.1/img.png)

        ![dataimg](data:image/svg+xml,<svg/>)

        ![httpimg](http://example.com/insecure.png)

        ![trav](/api/v1/uploads/../../etc/passwd)
        """

        let unsafeHTML = MarkdownHTMLRenderer.html(from: unsafeMarkdown)
        XCTAssertFalse(unsafeHTML.contains("<a "), "Unsafe links must never emit <a> elements")
        XCTAssertFalse(unsafeHTML.contains("<img "), "Unsafe images must never emit <img> elements")
        XCTAssertFalse(unsafeHTML.contains("javascript:"), "HTML must strip javascript: scheme")
        XCTAssertFalse(unsafeHTML.contains("file://"), "HTML must strip file:// scheme")
        XCTAssertFalse(unsafeHTML.contains("smb://"), "HTML must strip smb:// scheme")
        XCTAssertFalse(unsafeHTML.contains("data:"), "HTML must strip data: scheme")
        XCTAssertFalse(unsafeHTML.contains("http://example.com/insecure.png"), "HTML img must reject cleartext http://")
        XCTAssertFalse(unsafeHTML.contains("/api/v1/uploads/.."), "HTML img must reject upload path traversal")

        // Fallback label / alt text remains readable (paragraphs may retain trailing line breaks)
        let compactUnsafeHTML = unsafeHTML.replacingOccurrences(of: "\n</p>", with: "</p>")
        XCTAssertTrue(compactUnsafeHTML.contains("<p>js</p>"))
        XCTAssertTrue(compactUnsafeHTML.contains("<p>local</p>"))
        XCTAssertTrue(compactUnsafeHTML.contains("<p>fileimg</p>"))

        // Safe links & images are preserved
        let safeMarkdown = """
        [web](https://example.com/docs)

        [mail](mailto:user@example.com)

        [doc](\(uploadPath))

        ![safeweb](https://cdn.example.com/pic.png)

        ![safeup](\(uploadPath))
        """
        let safeHTML = MarkdownHTMLRenderer.html(from: safeMarkdown)
        XCTAssertTrue(safeHTML.contains("<a href=\"https://example.com/docs\">web</a>"))
        XCTAssertTrue(safeHTML.contains("<a href=\"mailto:user@example.com\">mail</a>"))
        XCTAssertTrue(safeHTML.contains("<a href=\"\(uploadPath)\">doc</a>"))
        XCTAssertTrue(safeHTML.contains("<img src=\"https://cdn.example.com/pic.png\" alt=\"safeweb\">"))
        XCTAssertTrue(safeHTML.contains("<img src=\"\(uploadPath)\" alt=\"safeup\">"))
    }

    // MARK: - MarkdownPasteboardWriter AST & Sanitization

    func testMarkdownPasteboardWriterASTOutputsAndLinkSanitization() throws {
        let pb = NSPasteboard.withUniqueName()
        defer { pb.releaseGlobally() }

        let markdown = """
        # Heading

        Safe [site](https://example.com/page) and [mail](mailto:a@b.com).
        Unsafe [js](javascript:alert(1)) [file](file:///etc/passwd) [smb](smb://10.0.0.1/s) [data](data:text/html,hi).
        ![offline](https://192.0.2.1/never-fetched.png)

        ---
        """
        let storageMarkdown = "STORAGE::" + markdown

        MarkdownPasteboardWriter.write(
            markdown: markdown,
            storageMarkdown: storageMarkdown,
            to: pb
        )

        // Plain-text & private lossless Markdown flavors
        XCTAssertEqual(pb.string(forType: .string), markdown)
        XCTAssertEqual(pb.string(forType: MarkdownPasteboardWriter.markdownType), storageMarkdown)

        // HTML flavor
        let htmlData = try XCTUnwrap(pb.data(forType: .html))
        let html = try XCTUnwrap(String(data: htmlData, encoding: .utf8))
        XCTAssertTrue(html.contains("<a href=\"https://example.com/page\">site</a>"))
        XCTAssertTrue(html.contains("<a href=\"mailto:a@b.com\">mail</a>"))
        XCTAssertFalse(html.contains("javascript:"))
        XCTAssertFalse(html.contains("file://"))
        XCTAssertFalse(html.contains("smb://"))
        XCTAssertFalse(html.contains("data:text/html"))

        // WebArchive flavor
        let archiveType = NSPasteboard.PasteboardType("com.apple.webarchive")
        let archiveData = try XCTUnwrap(pb.data(forType: archiveType))
        let plist = try XCTUnwrap(
            PropertyListSerialization.propertyList(from: archiveData, options: [], format: nil) as? [String: Any]
        )
        let mainResource = try XCTUnwrap(plist["WebMainResource"] as? [String: Any])
        let resourceData = try XCTUnwrap(mainResource["WebResourceData"] as? Data)
        let archiveHTML = try XCTUnwrap(String(data: resourceData, encoding: .utf8))
        XCTAssertTrue(archiveHTML.contains("https://example.com/page"))
        XCTAssertFalse(archiveHTML.contains("javascript:"))
        XCTAssertFalse(archiveHTML.contains("file://"))
        XCTAssertFalse(archiveHTML.contains("smb://"))

        // Pure-AppKit AST RTF flavor (no WebKit fetch, unsafe links stripped)
        let rtfData = try XCTUnwrap(pb.data(forType: .rtf))
        let rtfAttr = try XCTUnwrap(NSAttributedString(rtf: rtfData, documentAttributes: nil))
        XCTAssertTrue(rtfAttr.string.contains("Heading"))
        XCTAssertTrue(rtfAttr.string.contains("offline"))
        XCTAssertTrue(rtfAttr.string.contains(MarkdownPasteboardWriter.rtfRuleStandIn))

        var rtfLinks: [String] = []
        rtfAttr.enumerateAttribute(.link, in: NSRange(location: 0, length: rtfAttr.length), options: []) { value, _, _ in
            if let url = value as? URL {
                rtfLinks.append(url.absoluteString)
            } else if let str = value as? String {
                rtfLinks.append(str)
            }
        }
        XCTAssertTrue(rtfLinks.contains("https://example.com/page"))
        XCTAssertTrue(rtfLinks.contains("mailto:a@b.com"))
        for link in rtfLinks {
            let lower = link.lowercased()
            XCTAssertFalse(lower.hasPrefix("javascript:"), "RTF must strip javascript: link")
            XCTAssertFalse(lower.hasPrefix("file:"), "RTF must strip file: link")
            XCTAssertFalse(lower.hasPrefix("smb:"), "RTF must strip smb: link")
            XCTAssertFalse(lower.hasPrefix("data:"), "RTF must strip data: link")
        }
    }

    // MARK: - HTMLToMarkdownConverter Hardening

    func testHTMLToMarkdownConverterSanitizesLinksAndSurvivesDeepNesting() throws {
        let html = """
        <p>
          <a href="javascript:alert(1)">jslink</a>
          <a href="file:///etc/passwd">filelink</a>
          <a href="smb://10.0.0.1/s">smblink</a>
          <a href="data:text/html,boom">datalink</a>
          <a href="https://example.com/ok">safelink</a>
        </p>
        """
        let converted = try XCTUnwrap(HTMLToMarkdownConverter.markdown(fromHTML: html))
        XCTAssertTrue(converted.contains("[safelink](https://example.com/ok)"))
        XCTAssertTrue(converted.contains("jslink"))
        XCTAssertTrue(converted.contains("filelink"))
        XCTAssertFalse(converted.contains("javascript:"))
        XCTAssertFalse(converted.contains("file://"))
        XCTAssertFalse(converted.contains("smb://"))
        XCTAssertFalse(converted.contains("data:"))

        // 200-deep nested <div> tags must not stack overflow
        let deepDivs = String(repeating: "<div>", count: 200)
            + "<p>survived-deep-divs</p>"
            + String(repeating: "</div>", count: 200)
        let deepResult = HTMLToMarkdownConverter.markdown(fromHTML: deepDivs)
        XCTAssertEqual(deepResult, "survived-deep-divs")

        // 200-deep nested inline <span> tags must also terminate cleanly without stack overflow
        let deepSpans = "<p>"
            + String(repeating: "<span>", count: 200)
            + "survived-deep-spans"
            + String(repeating: "</span>", count: 200)
            + "</p>"
        let spanResult = HTMLToMarkdownConverter.markdown(fromHTML: deepSpans)
        XCTAssertEqual(spanResult, "survived-deep-spans")
    }

    // MARK: - BuiltinDirectives Sanitization

    func testBuiltinDirectivesNeutralizeAttributeBreakoutAndCSSInjection() {
        let font = FontDirective()
        let color = ColorDirective()

        // Attribute breakout & CSS injection on FontDirective
        let fontBreakout = DirectiveArguments(
            labeled: ["family": .string("Arial\" onclick=\"alert(1)")],
            positional: [],
            diagnostics: []
        )
        let fontBreakoutHTML = font.html(arguments: fontBreakout, bodyHTML: "hello")
        XCTAssertEqual(fontBreakoutHTML, "hello")
        XCTAssertFalse(fontBreakoutHTML.contains("onclick"))

        let fontCSSInject = DirectiveArguments(
            labeled: ["family": .string("Arial; background: url(https://evil.example/x)")],
            positional: [],
            diagnostics: []
        )
        XCTAssertEqual(font.html(arguments: fontCSSInject, bodyHTML: "hello"), "hello")

        let fontNonFinite = DirectiveArguments(
            labeled: ["size": .length(.nan, .point)],
            positional: [],
            diagnostics: []
        )
        XCTAssertEqual(font.html(arguments: fontNonFinite, bodyHTML: "hello"), "hello")

        // Safe FontDirective renders clean inline CSS
        let fontSafe = DirectiveArguments(
            labeled: [
                "size": .length(18, .point),
                "family": .string("SF Pro, Helvetica Neue"),
                "weight": .keyword("bold"),
            ],
            positional: [],
            diagnostics: []
        )
        XCTAssertEqual(
            font.html(arguments: fontSafe, bodyHTML: "title"),
            "<span style=\"font-size:18.0px;font-family:SF Pro, Helvetica Neue;font-weight:bold\">title</span>"
        )

        // Attribute breakout & CSS injection on ColorDirective
        let colorBreakout = DirectiveArguments(
            labeled: [:],
            positional: [.keyword("red\" onclick=\"alert(1)")],
            diagnostics: []
        )
        let colorBreakoutHTML = color.html(arguments: colorBreakout, bodyHTML: "text")
        XCTAssertEqual(colorBreakoutHTML, "text")
        XCTAssertFalse(colorBreakoutHTML.contains("onclick"))

        let colorCSSInject = DirectiveArguments(
            labeled: [:],
            positional: [.keyword("red;background:url(javascript:alert(1))")],
            diagnostics: []
        )
        XCTAssertEqual(color.html(arguments: colorCSSInject, bodyHTML: "text"), "text")

        let colorInvalidHex = DirectiveArguments(
            labeled: [:],
            positional: [.keyword("#12345")],
            diagnostics: []
        )
        XCTAssertEqual(color.html(arguments: colorInvalidHex, bodyHTML: "text"), "text")

        // Safe ColorDirective values
        let colorNamed = DirectiveArguments(labeled: [:], positional: [.keyword("red")], diagnostics: [])
        XCTAssertEqual(color.html(arguments: colorNamed, bodyHTML: "warn"), "<span style=\"color:red\">warn</span>")

        let colorHex = DirectiveArguments(labeled: [:], positional: [.keyword("#ff00aa")], diagnostics: [])
        XCTAssertEqual(color.html(arguments: colorHex, bodyHTML: "hex"), "<span style=\"color:#ff00aa\">hex</span>")

        // End-to-end rendering via MarkdownHTMLRenderer
        let rendered = MarkdownHTMLRenderer.html(
            from: "@font(family: \"Arial;color:red\"){safe} @color(blue){ok}",
            directives: [font, color]
        )
        XCTAssertEqual(rendered, "<p>safe <span style=\"color:blue\">ok</span></p>")
    }

    // MARK: - NativeTextView+PasteHandling & PasteboardImageReader

    func testNativeTextViewPasteHandlingFileGuardsAndPasteboardImageReader() throws {
        _ = NSApplication.shared

        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("vital-paste-guard-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        // Prepare target secret files + symlinks disguised as .txt
        let envTarget = tempDir.appendingPathComponent("secret.env")
        try Data("API_SECRET=ENV_LEAK_MARKER".utf8).write(to: envTarget)
        let envSymlink = tempDir.appendingPathComponent("disguised-env.txt")
        try FileManager.default.createSymbolicLink(at: envSymlink, withDestinationURL: envTarget)

        let keyTarget = tempDir.appendingPathComponent("private.key")
        try Data("PRIVATE_KEY=KEY_LEAK_MARKER".utf8).write(to: keyTarget)
        let keySymlink = tempDir.appendingPathComponent("disguised-key.txt")
        try FileManager.default.createSymbolicLink(at: keySymlink, withDestinationURL: keyTarget)

        // Prepare >2MB regular .txt file
        let oversizedFile = tempDir.appendingPathComponent("oversized.txt")
        var oversizedData = Data("OVERSIZED_LEAK_MARKER\n".utf8)
        oversizedData.append(Data(repeating: 0x41, count: 2_000_050))
        try oversizedData.write(to: oversizedFile)

        // Prepare valid regular .md file
        let validMarkdownFile = tempDir.appendingPathComponent("note.md")
        let validContent = "# Pasted Note\n\nSafe markdown body"
        try Data(validContent.utf8).write(to: validMarkdownFile)

        // Save and restore NSPasteboard.general cleanly because NativeTextView.paste(_:) reads it
        let general = NSPasteboard.general
        let savedSnapshot = snapshotPasteboard(general)
        defer { restorePasteboard(general, snapshot: savedSnapshot) }

        let tv = NativeTextView(frame: NSRect(x: 0, y: 0, width: 400, height: 200))
        tv.isEditable = true

        // 1. Reject symlink .txt -> .env
        tv.string = ""
        tv.setSelectedRange(NSRange(location: 0, length: 0))
        general.clearContents()
        general.writeObjects([envSymlink as NSURL])
        tv.paste(nil)
        XCTAssertFalse(tv.string.contains("ENV_LEAK_MARKER"), "Symlink .txt -> .env must be rejected")

        // 2. Reject symlink .txt -> .key
        tv.string = ""
        tv.setSelectedRange(NSRange(location: 0, length: 0))
        general.clearContents()
        general.writeObjects([keySymlink as NSURL])
        tv.paste(nil)
        XCTAssertFalse(tv.string.contains("KEY_LEAK_MARKER"), "Symlink .txt -> .key must be rejected")

        // 3. Reject >2MB .txt file
        tv.string = ""
        tv.setSelectedRange(NSRange(location: 0, length: 0))
        general.clearContents()
        general.writeObjects([oversizedFile as NSURL])
        tv.paste(nil)
        XCTAssertFalse(tv.string.contains("OVERSIZED_LEAK_MARKER"), ">2MB .txt file must be rejected")

        // 4. Accept valid regular .md file
        tv.string = ""
        tv.setSelectedRange(NSRange(location: 0, length: 0))
        general.clearContents()
        general.writeObjects([validMarkdownFile as NSURL])
        tv.paste(nil)
        XCTAssertEqual(tv.string, validContent, "Valid regular .md file must be pasted cleanly")

        // 5. PasteboardImageReader.hasPastableImageType works via metadata without decoding bitmaps
        let isolatedPB = NSPasteboard.withUniqueName()
        defer { isolatedPB.releaseGlobally() }

        // Undecodable TIFF payload: hasPastableImageType == true while imageData == nil
        isolatedPB.clearContents()
        isolatedPB.setData(Data("NOT_A_VALID_TIFF_IMAGE".utf8), forType: .tiff)
        XCTAssertTrue(PasteboardImageReader.hasPastableImageType(on: isolatedPB))
        XCTAssertNil(PasteboardImageReader.imageData(from: isolatedPB))

        // Non-existent .png file URL: extension check passes without reading disk or decoding
        isolatedPB.clearContents()
        let missingPNG = tempDir.appendingPathComponent("does-not-exist.png")
        isolatedPB.writeObjects([missingPNG as NSURL])
        XCTAssertTrue(PasteboardImageReader.hasPastableImageType(on: isolatedPB))

        // Non-image types return false
        isolatedPB.clearContents()
        isolatedPB.setString("plain text", forType: .string)
        XCTAssertFalse(PasteboardImageReader.hasPastableImageType(on: isolatedPB))

        isolatedPB.clearContents()
        isolatedPB.writeObjects([validMarkdownFile as NSURL])
        XCTAssertFalse(PasteboardImageReader.hasPastableImageType(on: isolatedPB))
    }

    // MARK: - MarkdownEngineCaches.clearAll() & EmbeddedImageCache

    func testMarkdownEngineCachesClearAllAndEmbeddedImageCacheEviction() throws {
        let fm = FileManager.default
        let tempRoot = fm.temporaryDirectory
        let dropDir = tempRoot.appendingPathComponent("MarkdownEngineDrop-test-\(UUID().uuidString)", isDirectory: true)
        let dropInnerFile = dropDir.appendingPathComponent("dropped.png")
        let dropSiblingFile = tempRoot.appendingPathComponent("MarkdownEngineDrop-file-\(UUID().uuidString).tmp")
        let unrelatedFile = tempRoot.appendingPathComponent("VitalKeep-\(UUID().uuidString).tmp")

        try fm.createDirectory(at: dropDir, withIntermediateDirectories: true)
        try Data("img".utf8).write(to: dropInnerFile)
        try Data("tmp".utf8).write(to: dropSiblingFile)
        try Data("keep".utf8).write(to: unrelatedFile)
        defer {
            try? fm.removeItem(at: dropDir)
            try? fm.removeItem(at: dropSiblingFile)
            try? fm.removeItem(at: unrelatedFile)
            MarkdownEngineCaches.clearAll()
        }

        // Populate EmbeddedImageCache and verify cache hit
        EmbeddedImageCache.shared.clear()
        let provider = CountingEmbeddedImageProvider()
        let services = MarkdownEditorServices(images: provider)
        let ref = ImageEmbedReference(name: "cache-probe-\(UUID().uuidString)")

        XCTAssertNotNil(EmbeddedImageCache.shared.image(for: ref, services: services))
        XCTAssertEqual(provider.callCount, 1)
        XCTAssertNotNil(EmbeddedImageCache.shared.image(for: ref, services: services))
        XCTAssertEqual(provider.callCount, 1, "Second lookup must hit EmbeddedImageCache")

        // clearAll() removes MarkdownEngineDrop-* temp entries and purges static caches
        MarkdownEngineCaches.clearAll()
        XCTAssertFalse(fm.fileExists(atPath: dropDir.path), "clearAll must delete MarkdownEngineDrop-* directories")
        XCTAssertFalse(fm.fileExists(atPath: dropSiblingFile.path), "clearAll must delete MarkdownEngineDrop-* files")
        XCTAssertTrue(fm.fileExists(atPath: unrelatedFile.path), "clearAll must not touch unrelated temp files")

        XCTAssertNotNil(EmbeddedImageCache.shared.image(for: ref, services: services))
        XCTAssertEqual(provider.callCount, 2, "clearAll must evict EmbeddedImageCache")

        // Direct EmbeddedImageCache.shared.clear() evicts cleanly
        EmbeddedImageCache.shared.clear()
        XCTAssertNotNil(EmbeddedImageCache.shared.image(for: ref, services: services))
        XCTAssertEqual(provider.callCount, 3)
    }

    // MARK: - VitalEntitySyntax & MarkdownDocumentView Parity

    func testVitalEntitySyntaxAndMarkdownDocumentViewParity() {
        let uLiveTask = "123e4567-e89b-12d3-a456-426614174001"
        let uInlineCode = "123e4567-e89b-12d3-a456-426614174002"
        let uTildeFence = "123e4567-e89b-12d3-a456-426614174003"
        let uFourTickInner = "123e4567-e89b-12d3-a456-426614174004"
        let uFourTickAfterInner = "123e4567-e89b-12d3-a456-426614174005"
        let uLiveInbox = "123e4567-e89b-12d3-a456-426614174006"

        let doc = """
        Live [[task:\(uLiveTask)]] and inline `[[task:\(uInlineCode)]]` example.

        ~~~markdown
        [[task:\(uTildeFence)]]
        ~~~

        ````markdown
        ```
        [[task:\(uFourTickInner)]]
        ```
        [[task:\(uFourTickAfterInner)]]
        ````

        Closing [[inbox:\(uLiveInbox)]]
        """

        // 1. VitalEntitySyntax extracts only live refs outside code spans & fences
        let extracted = VitalEntitySyntax.extractEntityRefs(from: doc)
        XCTAssertEqual(extracted.map(\.key), ["task:\(uLiveTask)", "inbox:\(uLiveInbox)"])

        // 2. stripInlineEntityTokens preserves inline code & 4-backtick fenced tokens verbatim
        let strippedInline = VitalEntitySyntax.stripInlineEntityTokens(
            from: "Check [[task:\(uLiveTask)]] and `[[task:\(uInlineCode)]]`"
        )
        XCTAssertFalse(strippedInline.contains(uLiveTask))
        XCTAssertTrue(strippedInline.contains("`[[task:\(uInlineCode)]]`"))

        let strippedFenced = VitalEntitySyntax.stripInlineEntityTokens(from: doc)
        XCTAssertFalse(strippedFenced.contains(uLiveTask))
        XCTAssertFalse(strippedFenced.contains(uLiveInbox))
        XCTAssertTrue(strippedFenced.contains("`[[task:\(uInlineCode)]]`"))
        XCTAssertTrue(strippedFenced.contains("[[task:\(uTildeFence)]]"))
        XCTAssertTrue(strippedFenced.contains("[[task:\(uFourTickInner)]]"))
        XCTAssertTrue(strippedFenced.contains("[[task:\(uFourTickAfterInner)]]"))

        // 3. CommonMark fence helpers: 4-backtick vs 3-backtick closing & backtick info string rule
        let fourTickOpen = VitalEntitySyntax.parseOpeningFence("````markdown")
        XCTAssertEqual(fourTickOpen?.char, "`")
        XCTAssertEqual(fourTickOpen?.length, 4)
        XCTAssertFalse(VitalEntitySyntax.isClosingFence("```", char: "`", minLength: 4))
        XCTAssertTrue(VitalEntitySyntax.isClosingFence("````", char: "`", minLength: 4))
        XCTAssertNil(VitalEntitySyntax.parseOpeningFence("```swift`bad"))

        let tildeOpen = VitalEntitySyntax.parseOpeningFence("~~~text")
        XCTAssertEqual(tildeOpen?.char, "~")
        XCTAssertEqual(tildeOpen?.length, 3)
        XCTAssertTrue(VitalEntitySyntax.isClosingFence("~~~~", char: "~", minLength: 3))

        // 4. MarkdownDocumentView block-parsing parity: H4–H6, inline images, and code-guarded entities
        MarkdownDocumentView.clearCache()
        defer { MarkdownDocumentView.clearCache() }

        // Consecutive H4, H5, H6 must parse as 3 separate heading blocks (not merged into 1 paragraph)
        let headingsDoc = "#### Heading Four\n##### Heading Five\n###### Heading Six"
        XCTAssertEqual(MarkdownDocumentView.cachedBlockCountForTesting(for: headingsDoc), 3)

        // 7 hashes is not a heading, so both lines merge into 1 paragraph
        let nonHeadingDoc = "####### Not a heading\ncontinuation line"
        XCTAssertEqual(MarkdownDocumentView.cachedBlockCountForTesting(for: nonHeadingDoc), 1)

        // Inline images split paragraph into [text, image, text, image, text] = 5 blocks
        let inlineImagesDoc = "Before ![web](https://example.com/a.png) mid ![up](/api/v1/uploads/\(uLiveTask)) after"
        XCTAssertEqual(MarkdownDocumentView.cachedBlockCountForTesting(for: inlineImagesDoc), 5)

        // Image syntax inside inline code span must stay a single paragraph block
        let inlineCodeImageDoc = "Literal `![code](https://example.com/a.png)` text"
        XCTAssertEqual(MarkdownDocumentView.cachedBlockCountForTesting(for: inlineCodeImageDoc), 1)

        // Code-span entity emits 1 paragraph block (no entity block); live entity emits 2 blocks
        let codeEntityPara = "Example `[[task:\(uInlineCode)]]` only"
        XCTAssertEqual(MarkdownDocumentView.cachedBlockCountForTesting(for: codeEntityPara), 1)
        let liveEntityPara = "See [[task:\(uLiveTask)]] now"
        XCTAssertEqual(MarkdownDocumentView.cachedBlockCountForTesting(for: liveEntityPara), 2)

        // 4-backtick nested fence with inner ``` and entity token parses as 1 code block (no leaked entity block)
        let nestedFenceDoc = """
        ````markdown
        ```
        [[task:\(uFourTickInner)]]
        ```
        [[task:\(uFourTickAfterInner)]]
        ````
        """
        XCTAssertEqual(MarkdownDocumentView.cachedBlockCountForTesting(for: nestedFenceDoc), 1)

        // Tilde fence containing entity token parses as 1 code block
        let tildeFenceDoc = """
        ~~~
        [[task:\(uTildeFence)]]
        ~~~
        """
        XCTAssertEqual(MarkdownDocumentView.cachedBlockCountForTesting(for: tildeFenceDoc), 1)
    }
}
