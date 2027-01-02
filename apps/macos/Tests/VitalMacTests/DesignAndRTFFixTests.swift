import AppKit
import Foundation
import XCTest
@testable import MarkdownEngine
@testable import VitalMac

@MainActor
final class DesignAndRTFFixTests: XCTestCase {

    // MARK: - C2: Pure-AppKit AST → RTF Paragraph Newlines & Empty-Alt Images

    func testMarkdownPasteboardWriterRTFHasNoDoubleNewlinesAndSkipsEmptyAltImages() throws {
        let markdown = "# Heading\n\nPara 1\n\nPara 2\n\n- Item 1"
        let attr = MarkdownPasteboardWriter.rtfAttributedString(from: markdown)

        XCTAssertEqual(attr.string, "Heading\nPara 1\nPara 2\n• Item 1")
        XCTAssertFalse(attr.string.contains("\n\n"), "RTF output must not contain double newlines between paragraphs")

        // Verify end-to-end NSPasteboard .rtf round-trip on an isolated pasteboard
        let pb = NSPasteboard.withUniqueName()
        defer { pb.releaseGlobally() }
        MarkdownPasteboardWriter.write(markdown: markdown, to: pb)

        let rtfData = try XCTUnwrap(pb.data(forType: .rtf))
        let decoded = try XCTUnwrap(NSAttributedString(rtf: rtfData, documentAttributes: nil))
        XCTAssertFalse(decoded.string.contains("\n\n"), "Serialized RTF must not contain double newlines between paragraphs")
        XCTAssertTrue(decoded.string.contains("Heading\nPara 1\nPara 2\n• Item 1"))

        // Empty-alt image-only paragraph must be skipped cleanly without emitting a phantom blank line
        let withEmptyAltImage = "Para 1\n\n![](https://example.com/banner.png)\n\nPara 2"
        let imgAttr = MarkdownPasteboardWriter.rtfAttributedString(from: withEmptyAltImage)
        XCTAssertEqual(imgAttr.string, "Para 1\nPara 2")
        XCTAssertFalse(imgAttr.string.contains("\n\n"))

        // Standalone empty-alt image-only document emits empty RTF string
        let onlyEmptyAltImage = "![](https://example.com/only.png)\n"
        XCTAssertEqual(MarkdownPasteboardWriter.rtfAttributedString(from: onlyEmptyAltImage).length, 0)
    }

    // MARK: - C3: VitalGraphicalCalendarPicker Exact Grid-Cell Hit-Testing & Month Tracking

    private func makeUTCDate(year: Int, month: Int, day: Int, hour: Int = 12, timeZone: TimeZone = TimeZone(secondsFromGMT: 0)!) throws -> Date {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = timeZone
        return try XCTUnwrap(cal.date(from: DateComponents(year: year, month: month, day: day, hour: hour)))
    }

    func testGraphicalCalendarDayCellRectExactHitTestingAcrossRowsMonthsAndTimeZones() throws {
        typealias Picker = VitalGraphicalCalendarPicker.TrackingDatePicker

        let utc = try XCTUnwrap(TimeZone(secondsFromGMT: 0))
        var sunCal = Calendar(identifier: .gregorian)
        sunCal.timeZone = utc
        sunCal.firstWeekday = 1 // Sunday

        // 140x120 grid -> exact 20x20 pt cells
        let daysRect = CGRect(x: 4, y: 38.5, width: 140, height: 120)

        // 1. March 2024: March 1 is Friday (row 0, col 5); March 31 is Sunday (row 5, col 0)
        let mar01 = try makeUTCDate(year: 2024, month: 3, day: 1)
        let mar31 = try makeUTCDate(year: 2024, month: 3, day: 31)
        let marMonthStart = Picker.monthStart(for: mar01, calendar: sunCal)

        let mar01Flipped = try XCTUnwrap(Picker.dayCellRect(for: mar01, in: daysRect, isFlipped: true, calendar: sunCal))
        XCTAssertEqual(mar01Flipped, CGRect(x: 104, y: 38.5, width: 20, height: 20))

        let mar01Unflipped = try XCTUnwrap(Picker.dayCellRect(for: mar01, in: daysRect, isFlipped: false, calendar: sunCal))
        XCTAssertEqual(mar01Unflipped, CGRect(x: 104, y: 138.5, width: 20, height: 20))

        let mar31Flipped = try XCTUnwrap(Picker.dayCellRect(for: mar31, in: daysRect, isFlipped: true, calendar: sunCal))
        XCTAssertEqual(mar31Flipped, CGRect(x: 4, y: 138.5, width: 20, height: 20))

        let mar31Unflipped = try XCTUnwrap(Picker.dayCellRect(for: mar31, in: daysRect, isFlipped: false, calendar: sunCal))
        XCTAssertEqual(mar31Unflipped, CGRect(x: 4, y: 38.5, width: 20, height: 20))

        // Exact cell click inside March 1 passes
        let mar01Center = CGPoint(x: mar01Flipped.midX, y: mar01Flipped.midY)
        XCTAssertTrue(Picker.isSameDayCellClick(
            downPoint: mar01Center,
            upPoint: CGPoint(x: mar01Center.x + 1, y: mar01Center.y + 1),
            date: mar01,
            displayedMonthStart: marMonthStart,
            daysRect: daysRect,
            isFlipped: true,
            calendar: sunCal
        ))

        // Empty leading cells (row 0, cols 0..4) must NEVER match March 1
        for emptyCol in 0..<5 {
            let emptyCenter = CGPoint(x: daysRect.minX + (CGFloat(emptyCol) + 0.5) * 20, y: daysRect.minY + 10)
            XCTAssertFalse(Picker.isSameDayCellClick(
                downPoint: emptyCenter,
                upPoint: emptyCenter,
                date: mar01,
                displayedMonthStart: marMonthStart,
                daysRect: daysRect,
                isFlipped: true,
                calendar: sunCal
            ), "Empty leading cell col \(emptyCol) must not match March 1")
        }

        // Adjacent date March 2 (row 0, col 6) must NOT match March 1
        let mar02Center = CGPoint(x: daysRect.minX + 6.5 * 20, y: daysRect.minY + 10)
        XCTAssertFalse(Picker.isSameDayCellClick(
            downPoint: mar02Center,
            upPoint: mar02Center,
            date: mar01,
            displayedMonthStart: marMonthStart,
            daysRect: daysRect,
            isFlipped: true,
            calendar: sunCal
        ))

        // Empty trailing cells (row 5, cols 1..6) must NEVER match March 31
        for emptyCol in 1..<7 {
            let emptyCenter = CGPoint(x: daysRect.minX + (CGFloat(emptyCol) + 0.5) * 20, y: daysRect.minY + 5.5 * 20)
            XCTAssertFalse(Picker.isSameDayCellClick(
                downPoint: emptyCenter,
                upPoint: emptyCenter,
                date: mar31,
                displayedMonthStart: marMonthStart,
                daysRect: daysRect,
                isFlipped: true,
                calendar: sunCal
            ), "Empty trailing cell col \(emptyCol) must not match March 31")
        }

        // Header seam just above row 0 must NOT match March 1 even within ±2pt
        let headerSeamPoint = CGPoint(x: mar01Center.x, y: daysRect.minY - 0.5)
        XCTAssertFalse(Picker.isSameDayCellClick(
            downPoint: headerSeamPoint,
            upPoint: headerSeamPoint,
            date: mar01,
            displayedMonthStart: marMonthStart,
            daysRect: daysRect,
            isFlipped: true,
            calendar: sunCal
        ))

        // Cancelled drag (mouseDown inside cell, mouseUp outside) and drag-in must NOT fire
        XCTAssertFalse(Picker.isSameDayCellClick(
            downPoint: mar01Center,
            upPoint: CGPoint(x: mar01Center.x, y: mar01Center.y + 40),
            date: mar01,
            displayedMonthStart: marMonthStart,
            daysRect: daysRect,
            isFlipped: true,
            calendar: sunCal
        ))
        XCTAssertFalse(Picker.isSameDayCellClick(
            downPoint: CGPoint(x: 14, y: 48.5),
            upPoint: mar01Center,
            date: mar01,
            displayedMonthStart: marMonthStart,
            daysRect: daysRect,
            isFlipped: true,
            calendar: sunCal
        ))

        // Cross-month browsing: when displayedMonthStart is April 2024, clicking March 1's pixel rect must NOT fire
        let aprMonthStart = Picker.monthStart(for: try makeUTCDate(year: 2024, month: 4, day: 1), calendar: sunCal)
        XCTAssertFalse(Picker.isSameDayCellClick(
            downPoint: mar01Center,
            upPoint: mar01Center,
            date: mar01,
            displayedMonthStart: aprMonthStart,
            daysRect: daysRect,
            isFlipped: true,
            calendar: sunCal
        ))

        // 2. Monday-first calendar shifts March 1 (Friday) from col 5 to col 4
        var monCal = sunCal
        monCal.firstWeekday = 2
        let mar01Mon = try XCTUnwrap(Picker.dayCellRect(for: mar01, in: daysRect, isFlipped: true, calendar: monCal))
        XCTAssertEqual(mar01Mon, CGRect(x: 84, y: 38.5, width: 20, height: 20))

        // 3. Month starting on firstWeekday (Sept 1, 2024 is Sunday -> row 0, col 0)
        let sep01 = try makeUTCDate(year: 2024, month: 9, day: 1)
        let sep01Rect = try XCTUnwrap(Picker.dayCellRect(for: sep01, in: daysRect, isFlipped: true, calendar: sunCal))
        XCTAssertEqual(sep01Rect, CGRect(x: 4, y: 38.5, width: 20, height: 20))

        // 4. Timezone boundary: 2024-03-31T20:00:00Z is Mar 31 (row 5, col 0) in UTC,
        //    but Apr 1 (Monday -> row 0, col 1) in Asia/Tokyo (+09:00)
        let boundaryInstant = try makeUTCDate(year: 2024, month: 3, day: 31, hour: 20)
        var tokyoCal = Calendar(identifier: .gregorian)
        tokyoCal.timeZone = try XCTUnwrap(TimeZone(identifier: "Asia/Tokyo"))
        tokyoCal.firstWeekday = 1

        let utcBoundaryRect = try XCTUnwrap(Picker.dayCellRect(for: boundaryInstant, in: daysRect, isFlipped: true, calendar: sunCal))
        let tokyoBoundaryRect = try XCTUnwrap(Picker.dayCellRect(for: boundaryInstant, in: daysRect, isFlipped: true, calendar: tokyoCal))
        XCTAssertEqual(utcBoundaryRect, CGRect(x: 4, y: 138.5, width: 20, height: 20))
        XCTAssertEqual(tokyoBoundaryRect, CGRect(x: 24, y: 38.5, width: 20, height: 20))

        // 5. Header navigation tracking (<, •, >) updates displayedMonthStart accurately
        let picker = Picker()
        picker.calendar = sunCal
        picker.timeZone = utc
        picker.dateValue = mar01
        picker.syncDisplayedMonthToDateValue()
        XCTAssertTrue(Picker.isSameMonth(try XCTUnwrap(picker.displayedMonthStart), mar01, calendar: sunCal))

        let sampleBounds = CGRect(x: 0, y: 0, width: 138.5, height: 148)
        XCTAssertEqual(Picker.headerNavigationAction(for: CGPoint(x: 100.5, y: 138), in: sampleBounds, isFlipped: false), .previousMonth)
        XCTAssertEqual(Picker.headerNavigationAction(for: CGPoint(x: 115.0, y: 138), in: sampleBounds, isFlipped: false), .resetToSelectedMonth)
        XCTAssertEqual(Picker.headerNavigationAction(for: CGPoint(x: 129.0, y: 138), in: sampleBounds, isFlipped: false), .nextMonth)
        XCTAssertNil(Picker.headerNavigationAction(for: CGPoint(x: 40, y: 138), in: sampleBounds, isFlipped: false))

        picker.applyHeaderNavigation(.nextMonth, calendar: sunCal)
        XCTAssertFalse(Picker.isSameMonth(try XCTUnwrap(picker.displayedMonthStart), mar01, calendar: sunCal))
        picker.applyHeaderNavigation(.previousMonth, calendar: sunCal)
        XCTAssertTrue(Picker.isSameMonth(try XCTUnwrap(picker.displayedMonthStart), mar01, calendar: sunCal))
        picker.applyHeaderNavigation(.nextMonth, calendar: sunCal)
        picker.applyHeaderNavigation(.nextMonth, calendar: sunCal)
        picker.applyHeaderNavigation(.resetToSelectedMonth, calendar: sunCal)
        XCTAssertTrue(Picker.isSameMonth(try XCTUnwrap(picker.displayedMonthStart), mar01, calendar: sunCal))
    }

    // MARK: - C4: MarkdownDocumentView Linked Images & Emphasis Safety

    func testMarkdownDocumentViewLinkedImagesAndEmphasisSafety() {
        // 1. Standalone linked image parses into a single clickable .image block with no literal `[` / `](...)`
        let linkedBadge = "[![Badge](https://example.com/badge.png)](https://example.com/repo)"
        let standaloneBlocks = MarkdownDocumentView.parseBlocksForTesting(from: linkedBadge)
        XCTAssertEqual(standaloneBlocks.count, 1)
        if case .image(let alt, let url, let attId, let linkURL) = standaloneBlocks.first?.kind {
            XCTAssertEqual(alt, "Badge")
            XCTAssertEqual(url, "https://example.com/badge.png")
            XCTAssertNil(attId)
            XCTAssertEqual(linkURL, "https://example.com/repo")
        } else {
            XCTFail("Expected single clickable .image block, got \(String(describing: standaloneBlocks.first?.kind))")
        }

        // 2. Inline linked image surrounded by text produces [paragraph, image(linkURL), paragraph] with no stray brackets
        let inlineLinked = "Build [![Badge](https://example.com/badge.png)](https://example.com/repo) passing"
        let inlineBlocks = MarkdownDocumentView.parseBlocksForTesting(from: inlineLinked)
        XCTAssertEqual(inlineBlocks.count, 3)
        if case .paragraph(let before) = inlineBlocks[0].kind,
           case .image(let alt, let url, let attId, let linkURL) = inlineBlocks[1].kind,
           case .paragraph(let after) = inlineBlocks[2].kind {
            XCTAssertEqual(String(before.characters), "Build")
            XCTAssertEqual(alt, "Badge")
            XCTAssertEqual(url, "https://example.com/badge.png")
            XCTAssertNil(attId)
            XCTAssertEqual(linkURL, "https://example.com/repo")
            XCTAssertEqual(String(after.characters), "passing")
        } else {
            XCTFail("Expected [paragraph, clickable image, paragraph], got \(inlineBlocks.map(\.kind))")
        }

        // 3. Unsafe linkURL (`javascript:`) is stripped while preserving the image without broken bracket fragments
        let unsafeStandalone = "[![Badge](https://example.com/badge.png)](javascript:alert(1))"
        let unsafeStandaloneBlocks = MarkdownDocumentView.parseBlocksForTesting(from: unsafeStandalone)
        XCTAssertEqual(unsafeStandaloneBlocks.count, 1)
        if case .image(let alt, let url, _, let linkURL) = unsafeStandaloneBlocks[0].kind {
            XCTAssertEqual(alt, "Badge")
            XCTAssertEqual(url, "https://example.com/badge.png")
            XCTAssertNil(linkURL, "Unsafe javascript: linkURL must be stripped")
        } else {
            XCTFail("Expected .image block for unsafe linked image")
        }

        let unsafeInline = "Check [![Badge](https://example.com/badge.png)](javascript:alert(1)) now"
        let unsafeInlineBlocks = MarkdownDocumentView.parseBlocksForTesting(from: unsafeInline)
        XCTAssertEqual(unsafeInlineBlocks.count, 3)
        if case .paragraph(let left) = unsafeInlineBlocks[0].kind,
           case .image(_, _, _, let linkURL) = unsafeInlineBlocks[1].kind,
           case .paragraph(let right) = unsafeInlineBlocks[2].kind {
            XCTAssertEqual(String(left.characters), "Check")
            XCTAssertNil(linkURL, "Unsafe inline javascript: linkURL must be stripped")
            XCTAssertEqual(String(right.characters), "now")
        } else {
            XCTFail("Expected [paragraph, sanitized image, paragraph]")
        }

        // 4. Bare inline image inside unclosed emphasis (`**...**`, `*...*`, `_..._`) never leaves dangling delimiters
        let boldWithImage = "**see ![img](https://example.com/a.png) here**"
        let boldBlocks = MarkdownDocumentView.parseBlocksForTesting(from: boldWithImage)
        XCTAssertEqual(boldBlocks.count, 1, "Image nested inside **...** must not split bold delimiters across blocks")
        if case .paragraph(let attr) = boldBlocks[0].kind {
            let rendered = String(attr.characters)
            XCTAssertFalse(rendered.contains("**"), "Rendered paragraph must not contain dangling '**': \(rendered)")
            XCTAssertTrue(rendered.contains("see"))
            XCTAssertTrue(rendered.contains("here"))
        } else {
            XCTFail("Expected single paragraph block for emphasis-wrapped inline image")
        }

        let italicWithImage = "*see ![img](https://example.com/a.png) here*"
        let italicBlocks = MarkdownDocumentView.parseBlocksForTesting(from: italicWithImage)
        XCTAssertEqual(italicBlocks.count, 1)
        if case .paragraph(let attr) = italicBlocks[0].kind {
            XCTAssertFalse(String(attr.characters).contains("*"))
        } else {
            XCTFail("Expected single paragraph block for *...*-wrapped inline image")
        }

        let underscoreWithImage = "_see ![img](https://example.com/a.png) here_"
        let underscoreBlocks = MarkdownDocumentView.parseBlocksForTesting(from: underscoreWithImage)
        XCTAssertEqual(underscoreBlocks.count, 1)
        if case .paragraph(let attr) = underscoreBlocks[0].kind {
            XCTAssertFalse(String(attr.characters).contains("_"))
        } else {
            XCTFail("Expected single paragraph block for _..._-wrapped inline image")
        }

        // Tightly wrapped bold image (`**![img](...)**`) and image followed by closed bold + subsequent standalone image
        let tightBoldImage = "**![img](https://example.com/a.png)**"
        let tightBoldBlocks = MarkdownDocumentView.parseBlocksForTesting(from: tightBoldImage)
        XCTAssertEqual(tightBoldBlocks.count, 1)
        if case .paragraph(let attr) = tightBoldBlocks[0].kind {
            XCTAssertFalse(String(attr.characters).contains("**"))
        } else {
            XCTFail("Expected single paragraph block for **![img](...)**")
        }

        let boldThenLaterImage = "**see ![img](https://example.com/a.png)** and ![second](https://example.com/b.png)"
        let boldThenLaterBlocks = MarkdownDocumentView.parseBlocksForTesting(from: boldThenLaterImage)
        XCTAssertEqual(boldThenLaterBlocks.count, 2)
        if case .paragraph(let attr) = boldThenLaterBlocks[0].kind,
           case .image(let alt2, let url2, _, _) = boldThenLaterBlocks[1].kind {
            XCTAssertFalse(String(attr.characters).contains("**"))
            XCTAssertEqual(alt2, "second")
            XCTAssertEqual(url2, "https://example.com/b.png")
        } else {
            XCTFail("Expected [paragraph, second image] after emphasis closes")
        }

        // 5. Closed emphasis or intraword underscores before a bare inline image still split cleanly
        let closedEmphasis = "**bold** ![img](https://example.com/a.png) *italic*"
        let closedBlocks = MarkdownDocumentView.parseBlocksForTesting(from: closedEmphasis)
        XCTAssertEqual(closedBlocks.count, 3)

        let intrawordUnderscore = "snake_case_var ![img](https://example.com/a.png) done"
        let snakeBlocks = MarkdownDocumentView.parseBlocksForTesting(from: intrawordUnderscore)
        XCTAssertEqual(snakeBlocks.count, 3)
    }

    // MARK: - C5: VitalMarkdownBusScope Lazy Notifications & Zero-Task Unregistered Deinit

    func testVitalMarkdownBusScopeAvoidsEagerAllocationsAndUnregisteredDeinitTasks() async {
        VitalMarkdownEditorRegistry.resetDeinitUnregisterCountForTesting()
        defer { VitalMarkdownEditorRegistry.resetDeinitUnregisterCountForTesting() }

        // 1. Throwaway unregistered scopes (as created during SwiftUI view re-evaluation) must not materialize
        //    the bus or spawn any deinit @MainActor unregister Task.
        var droppedIds: [UUID] = []
        for _ in 0..<5 {
            let throwaway = VitalMarkdownBusScope()
            droppedIds.append(throwaway.id)
            XCTAssertFalse(throwaway.didRegister)
            XCTAssertFalse(throwaway.hasUploadTasks)
            XCTAssertFalse(throwaway.hasMaterializedBusForTesting)
        }
        await Task.yield()
        try? await Task.sleep(nanoseconds: 30_000_000)

        XCTAssertEqual(
            VitalMarkdownEditorRegistry.deinitUnregisterCountForTesting,
            0,
            "Dropping unregistered VitalMarkdownBusScope instances must not spawn deinit unregister Tasks"
        )
        for id in droppedIds {
            XCTAssertFalse(VitalMarkdownEditorRegistry.isScopeRegistered(id))
        }

        // 2. Notification names are preserved identically and isolated across scopes
        let scopeA = VitalMarkdownBusScope()
        let scopeB = VitalMarkdownBusScope()
        let prefixA = "plus.aimo.vital.md.\(scopeA.id.uuidString)."

        XCTAssertEqual(scopeA.applyTaskListName.rawValue, prefixA + "taskList")
        XCTAssertEqual(scopeA.selectionFormattingName.rawValue, prefixA + "selFormatting")
        XCTAssertEqual(scopeA.findResultsName.rawValue, prefixA + "findResults")
        XCTAssertFalse(scopeA.hasMaterializedBusForTesting, "Reading single notification accessors must not materialize full bus")

        let busA = scopeA.bus
        XCTAssertTrue(scopeA.hasMaterializedBusForTesting)
        XCTAssertEqual(busA.applyBoldRequest?.rawValue, prefixA + "bold")
        XCTAssertEqual(busA.applyItalicRequest?.rawValue, prefixA + "italic")
        XCTAssertEqual(busA.applyHeadingRequest?.rawValue, prefixA + "heading")
        XCTAssertEqual(busA.applyHighlightRequest?.rawValue, prefixA + "highlight")
        XCTAssertEqual(busA.applyStrikethroughRequest?.rawValue, prefixA + "strike")
        XCTAssertEqual(busA.applyInlineCodeRequest?.rawValue, prefixA + "inlineCode")
        XCTAssertEqual(busA.applyBlockquoteRequest?.rawValue, prefixA + "quote")
        XCTAssertEqual(busA.applyUnorderedListRequest?.rawValue, prefixA + "ul")
        XCTAssertEqual(busA.applyOrderedListRequest?.rawValue, prefixA + "ol")
        XCTAssertEqual(busA.applyTaskListRequest, scopeA.applyTaskListName)
        XCTAssertEqual(busA.applyLinkRequest?.rawValue, prefixA + "link")
        XCTAssertEqual(busA.applyCodeBlockRequest?.rawValue, prefixA + "codeBlock")
        XCTAssertEqual(busA.applyHorizontalRuleRequest?.rawValue, prefixA + "hr")
        XCTAssertEqual(busA.applyInsertTextRequest?.rawValue, prefixA + "insertText")
        XCTAssertNil(busA.selectionBoldDidChange)
        XCTAssertNil(busA.selectionItalicDidChange)
        XCTAssertEqual(busA.selectionFormattingDidChange, scopeA.selectionFormattingName)
        XCTAssertEqual(busA.findClearHighlights?.rawValue, prefixA + "findClear")
        XCTAssertEqual(busA.findQuery?.rawValue, prefixA + "findQuery")
        XCTAssertEqual(busA.findResults, scopeA.findResultsName)
        XCTAssertEqual(busA.replaceCurrent?.rawValue, prefixA + "replaceCurrent")
        XCTAssertEqual(busA.replaceAll?.rawValue, prefixA + "replaceAll")
        XCTAssertEqual(scopeA.bus, busA)
        XCTAssertNotEqual(scopeA.bus.applyBoldRequest, scopeB.bus.applyBoldRequest)

        // 3. A scope that actually registered in VitalMarkdownEditorRegistry DOES unregister on deinit if not explicitly unregistered
        var registeredId: UUID?
        do {
            let liveScope = VitalMarkdownBusScope()
            registeredId = liveScope.id
            VitalMarkdownEditorRegistry.setFindBarOpen(true, scopeId: liveScope.id)
            XCTAssertTrue(VitalMarkdownEditorRegistry.isScopeRegistered(liveScope.id))
        }
        for _ in 0..<40 {
            if let registeredId, !VitalMarkdownEditorRegistry.isScopeRegistered(registeredId) {
                break
            }
            try? await Task.sleep(nanoseconds: 5_000_000)
        }
        if let registeredId {
            XCTAssertFalse(VitalMarkdownEditorRegistry.isScopeRegistered(registeredId))
            XCTAssertGreaterThanOrEqual(VitalMarkdownEditorRegistry.deinitUnregisterCountForTesting, 1)
        }
    }
}
