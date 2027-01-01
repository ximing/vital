import AppKit
import SwiftUI

/// ScrollView subclass that keeps the embedded `NSTextView` at least as tall as the visible viewport,
/// ensuring clicks in empty space below short text focus the editor and multiline placeholders are never clipped.
private final class VitalTextScrollView: NSScrollView {
    override func layout() {
        super.layout()
        guard let tv = documentView as? NSTextView else { return }
        let targetHeight = max(contentSize.height, 44)
        if abs(tv.minSize.height - targetHeight) > 0.5 {
            tv.minSize = NSSize(width: 0, height: targetHeight)
        }
        if tv.frame.height < targetHeight {
            tv.frame.size.height = targetHeight
        }
    }
}

/// AppKit NSTextView wrapper with IME-safe editing, wrapped placeholder, Cmd+Return commit, and file drop.
struct NativeTextEditor: NSViewRepresentable {
    @Binding var text: String
    var fontSize: CGFloat = 14
    var placeholder: String = ""
    var autoFocus: Bool = false
    var onCommit: (() -> Void)? = nil
    var onDropFiles: (([URL]) -> Void)? = nil

    func makeCoordinator() -> Coordinator {
        Coordinator(self)
    }

    func makeNSView(context: Context) -> NSScrollView {
        let scrollView = VitalTextScrollView()
        scrollView.hasVerticalScroller = true
        scrollView.hasHorizontalScroller = false
        scrollView.drawsBackground = false
        scrollView.borderType = .noBorder

        let storage = NSTextStorage()
        let layoutManager = NSLayoutManager()
        storage.addLayoutManager(layoutManager)
        let container = NSTextContainer(containerSize: NSSize(width: 400, height: CGFloat.greatestFiniteMagnitude))
        container.widthTracksTextView = true
        layoutManager.addTextContainer(container)

        let textView = VitalNSTextView(frame: .zero, textContainer: container)
        textView.delegate = context.coordinator
        textView.isRichText = false
        textView.allowsUndo = true
        textView.isAutomaticQuoteSubstitutionEnabled = false
        textView.isAutomaticDashSubstitutionEnabled = false
        textView.isAutomaticTextReplacementEnabled = false
        textView.font = NSFont.systemFont(ofSize: fontSize)
        textView.textColor = NSColor.labelColor
        textView.insertionPointColor = NSColor(Theme.accent)
        textView.drawsBackground = false
        textView.textContainerInset = NSSize(width: 4, height: 8)
        textView.isVerticallyResizable = true
        textView.isHorizontallyResizable = false
        textView.autoresizingMask = [.width]
        textView.string = text
        textView.placeholderText = placeholder
        textView.onCommit = onCommit
        textView.onDropFiles = onDropFiles
        context.coordinator.wasEmpty = text.isEmpty

        scrollView.documentView = textView
        if autoFocus {
            DispatchQueue.main.async {
                textView.window?.makeFirstResponder(textView)
            }
        }
        return scrollView
    }

    func updateNSView(_ scrollView: NSScrollView, context: Context) {
        context.coordinator.parent = self
        guard let textView = scrollView.documentView as? VitalNSTextView else { return }
        textView.onCommit = onCommit
        textView.onDropFiles = onDropFiles
        textView.placeholderText = placeholder
        textView.insertionPointColor = NSColor(Theme.accent)
        if textView.font?.pointSize != fontSize {
            textView.font = NSFont.systemFont(ofSize: fontSize)
        }
        if !textView.hasMarkedText() && textView.string != text {
            let maxLen = (text as NSString).length
            let clamped: [NSValue] = textView.selectedRanges.compactMap { val in
                let r = val.rangeValue
                let loc = min(r.location, maxLen)
                let len = min(r.length, max(0, maxLen - loc))
                return NSValue(range: NSRange(location: loc, length: len))
            }
            context.coordinator.isApplyingExternalUpdate = true
            defer { context.coordinator.isApplyingExternalUpdate = false }

            let fullRange = NSRange(location: 0, length: (textView.string as NSString).length)
            if textView.window?.firstResponder === textView,
               textView.shouldChangeText(in: fullRange, replacementString: text) {
                textView.replaceCharacters(in: fullRange, with: text)
                textView.didChangeText()
            } else {
                textView.string = text
            }
            textView.selectedRanges = clamped.isEmpty ? [NSValue(range: NSRange(location: maxLen, length: 0))] : clamped
            context.coordinator.wasEmpty = text.isEmpty
            textView.needsDisplay = true
        }
    }

    final class Coordinator: NSObject, NSTextViewDelegate {
        var parent: NativeTextEditor
        var isApplyingExternalUpdate: Bool = false
        var wasEmpty: Bool = true
        init(_ parent: NativeTextEditor) { self.parent = parent }

        func textDidChange(_ notification: Notification) {
            guard !isApplyingExternalUpdate,
                  let tv = notification.object as? VitalNSTextView else { return }
            if !tv.hasMarkedText() && parent.text != tv.string {
                parent.text = tv.string
            }
            let nowEmpty = tv.string.isEmpty
            if nowEmpty != wasEmpty || tv.hasMarkedText() {
                wasEmpty = nowEmpty
                tv.needsDisplay = true
            }
        }
    }
}

final class VitalNSTextView: NSTextView {
    var placeholderText: String = ""
    var onCommit: (() -> Void)?
    private var fileDropRegistered = false
    var onDropFiles: (([URL]) -> Void)? {
        didSet {
            let wantsFileDrop = (onDropFiles != nil)
            guard wantsFileDrop != fileDropRegistered else { return }
            fileDropRegistered = wantsFileDrop
            if wantsFileDrop {
                if !registeredDraggedTypes.contains(.fileURL) {
                    registerForDraggedTypes(registeredDraggedTypes + [.fileURL])
                }
            } else {
                let remaining = registeredDraggedTypes.filter { $0 != .fileURL }
                registerForDraggedTypes(remaining)
            }
        }
    }

    override init(frame frameRect: NSRect, textContainer container: NSTextContainer?) {
        super.init(frame: frameRect, textContainer: container)
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        if string.isEmpty && !placeholderText.isEmpty && !hasMarkedText() {
            let para = NSMutableParagraphStyle()
            para.lineBreakMode = .byWordWrapping
            para.lineSpacing = 4
            let attrs: [NSAttributedString.Key: Any] = [
                .font: font ?? NSFont.systemFont(ofSize: 14),
                .foregroundColor: NSColor.placeholderTextColor,
                .paragraphStyle: para,
            ]
            let x = textContainerInset.width + 5
            let y = textContainerInset.height
            let rect = NSRect(x: x, y: y, width: max(40, bounds.width - x * 2), height: max(44, bounds.height - y * 2))
            (placeholderText as NSString).draw(in: rect, withAttributes: attrs)
        }
    }

    override func unmarkText() {
        let hadMarkedBefore = hasMarkedText()
        super.unmarkText()
        guard hadMarkedBefore, !hasMarkedText() else { return }
        didChangeText()
        needsDisplay = true
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        guard window?.firstResponder === self,
              (event.keyCode == 36 || event.keyCode == 76),
              event.modifierFlags.intersection(.deviceIndependentFlagsMask) == .command else {
            return super.performKeyEquivalent(with: event)
        }
        // Swallow Cmd+Return while IME composition is active so outer SwiftUI shortcuts never submit uncommitted text.
        if hasMarkedText() { return true }
        onCommit?()
        return true
    }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        guard onDropFiles != nil else { return super.draggingEntered(sender) }
        if sender.draggingPasteboard.canReadObject(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) {
            return .copy
        }
        return super.draggingEntered(sender)
    }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        guard let onDropFiles else { return super.performDragOperation(sender) }
        if let urls = sender.draggingPasteboard.readObjects(
            forClasses: [NSURL.self],
            options: [.urlReadingFileURLsOnly: true]
        ) as? [URL], !urls.isEmpty {
            onDropFiles(urls)
            return true
        }
        return super.performDragOperation(sender)
    }
}
