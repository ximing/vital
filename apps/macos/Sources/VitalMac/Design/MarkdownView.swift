import AppKit
import ImageIO
import SwiftUI

/// Non-isolated streaming image downloader & decoder running completely off `@MainActor`.
/// Enforces a hard 16 MB limit in both `didReceive response:` and chunked `didReceive data:`,
/// cancels immediately on Swift `Task` cancellation, and decodes to `CGImage` on a background executor.
final class BoundedImageDownloader: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    static let shared = BoundedImageDownloader()
    static let maxBytes = 16 * 1024 * 1024

    private final class ActiveDownload {
        let maxBytes: Int
        var data = Data()
        var continuation: CheckedContinuation<Data?, Never>?
        var finished = false

        init(maxBytes: Int, continuation: CheckedContinuation<Data?, Never>) {
            self.maxBytes = maxBytes
            self.continuation = continuation
        }
    }

    private final class CancellationBox: @unchecked Sendable {
        private let lock = NSLock()
        private var cancelled = false
        private var task: URLSessionDataTask?

        func attach(_ task: URLSessionDataTask) -> Bool {
            lock.lock()
            defer { lock.unlock() }
            if cancelled { return false }
            self.task = task
            return true
        }

        func cancel() {
            lock.lock()
            cancelled = true
            let current = task
            task = nil
            lock.unlock()
            current?.cancel()
        }
    }

    private let lock = NSLock()
    private var downloads: [Int: ActiveDownload] = [:]
    private var _session: URLSession?
    private let delegateQueue: OperationQueue = {
        let q = OperationQueue()
        q.name = "plus.aimo.vital.mac.image-downloader"
        q.qualityOfService = .utility
        // URLSession requires a serial delegateQueue so per-task response/data/completion callbacks stay strictly ordered.
        q.maxConcurrentOperationCount = 1
        return q
    }()

    private func getSession() -> URLSession {
        lock.lock()
        defer { lock.unlock() }
        if let existing = _session { return existing }
        let cfg = URLSessionConfiguration.ephemeral
        cfg.httpShouldSetCookies = false
        cfg.httpCookieAcceptPolicy = .never
        cfg.timeoutIntervalForRequest = 15
        cfg.timeoutIntervalForResource = 30
        let created = URLSession(configuration: cfg, delegate: self, delegateQueue: delegateQueue)
        _session = created
        return created
    }

    func fetchAndDecodeCGImage(
        url: URL,
        maxBytes: Int = BoundedImageDownloader.maxBytes,
        maxPixelSize: CGFloat = 1600
    ) async -> CGImage? {
        guard !Task.isCancelled else { return nil }
        guard let data = await downloadData(url: url, maxBytes: maxBytes),
              !Task.isCancelled,
              !data.isEmpty else {
            return nil
        }
        return decodeCGImage(data: data, maxPixelSize: maxPixelSize)
    }

    private func decodeCGImage(data: Data, maxPixelSize: CGFloat) -> CGImage? {
        guard let src = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        let clampedMaxPixel = max(64, Int(maxPixelSize.rounded()))
        let opts: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: clampedMaxPixel,
        ]
        return CGImageSourceCreateThumbnailAtIndex(src, 0, opts as CFDictionary)
            ?? CGImageSourceCreateImageAtIndex(src, 0, nil)
    }

    private func downloadData(url: URL, maxBytes: Int) async -> Data? {
        if Task.isCancelled { return nil }
        let cancelBox = CancellationBox()
        let session = getSession()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                let task = session.dataTask(with: URLRequest(url: url))
                let taskId = task.taskIdentifier
                let entry = ActiveDownload(maxBytes: maxBytes, continuation: continuation)

                lock.lock()
                downloads[taskId] = entry
                lock.unlock()

                if !cancelBox.attach(task) {
                    finishDownload(taskId: taskId, result: nil)
                    task.cancel()
                    return
                }
                task.resume()
            }
        } onCancel: {
            cancelBox.cancel()
        }
    }

    private func finishDownload(taskId: Int, result: Data?) {
        let continuation: CheckedContinuation<Data?, Never>?
        lock.lock()
        if let entry = downloads.removeValue(forKey: taskId), !entry.finished {
            entry.finished = true
            continuation = entry.continuation
            entry.continuation = nil
        } else {
            continuation = nil
        }
        lock.unlock()
        continuation?.resume(returning: result)
    }

    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping (URLRequest?) -> Void
    ) {
        if let url = request.url,
           let scheme = url.scheme?.lowercased(),
           (scheme == "http" || scheme == "https"),
           !(url.host ?? "").isEmpty {
            completionHandler(request)
        } else {
            completionHandler(nil)
        }
    }

    func urlSession(
        _ session: URLSession,
        dataTask: URLSessionDataTask,
        didReceive response: URLResponse,
        completionHandler: @escaping (URLSession.ResponseDisposition) -> Void
    ) {
        let taskId = dataTask.taskIdentifier
        guard let http = response as? HTTPURLResponse,
              (200..<300).contains(http.statusCode) else {
            completionHandler(.cancel)
            finishDownload(taskId: taskId, result: nil)
            return
        }
        var shouldCancel = false
        lock.lock()
        if let entry = downloads[taskId], !entry.finished {
            if http.expectedContentLength > Int64(entry.maxBytes) {
                shouldCancel = true
            } else if http.expectedContentLength > 0 {
                entry.data.reserveCapacity(min(entry.maxBytes, Int(http.expectedContentLength)))
            }
        } else {
            shouldCancel = true
        }
        lock.unlock()
        if shouldCancel {
            completionHandler(.cancel)
            finishDownload(taskId: taskId, result: nil)
        } else {
            completionHandler(.allow)
        }
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        let taskId = dataTask.taskIdentifier
        var exceeded = false
        lock.lock()
        if let entry = downloads[taskId], !entry.finished {
            if entry.data.count + data.count > entry.maxBytes {
                entry.data.removeAll(keepingCapacity: false)
                exceeded = true
            } else {
                entry.data.append(data)
            }
        } else {
            exceeded = true
        }
        lock.unlock()
        if exceeded {
            dataTask.cancel()
            finishDownload(taskId: taskId, result: nil)
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        let taskId = task.taskIdentifier
        let continuation: CheckedContinuation<Data?, Never>?
        let resultData: Data?
        lock.lock()
        if let entry = downloads.removeValue(forKey: taskId), !entry.finished {
            entry.finished = true
            continuation = entry.continuation
            entry.continuation = nil
            resultData = (error == nil && !entry.data.isEmpty) ? entry.data : nil
        } else {
            continuation = nil
            resultData = nil
        }
        lock.unlock()
        continuation?.resume(returning: resultData)
    }
}

/// Bounded in-memory image cache for Inbox reader & attachment galleries (auto-purged when window closes).
/// Costs are estimated from decoded bitmap dimensions (`w * h * 4`) to bound real RAM accurately.
/// A monotonic `generation` counter guards against sign-out / window-close races where an in-flight
/// download finishes after `clear()` and would otherwise repopulate stale user images.
final class RemoteImageCache: @unchecked Sendable {
    static let shared = RemoteImageCache()
    private let lock = NSLock()
    private var generation: UInt64 = 0
    private let cache: NSCache<NSString, NSImage> = {
        let c = NSCache<NSString, NSImage>()
        c.countLimit = 60
        c.totalCostLimit = 48 * 1024 * 1024
        return c
    }()

    func currentGeneration() -> UInt64 {
        lock.lock()
        defer { lock.unlock() }
        return generation
    }

    func cachedImageSync(for key: String) -> NSImage? {
        cache.object(forKey: key as NSString)
    }

    func image(for key: String) -> NSImage? {
        cache.object(forKey: key as NSString)
    }

    @discardableResult
    func store(_ image: NSImage, for key: String, expectedGeneration: UInt64) -> Bool {
        let pixelCost: Int
        if let rep = image.representations.first, rep.pixelsWide > 0, rep.pixelsHigh > 0 {
            pixelCost = rep.pixelsWide * rep.pixelsHigh * 4
        } else {
            pixelCost = max(64 * 1024, Int(image.size.width * image.size.height * 4))
        }
        lock.lock()
        defer { lock.unlock() }
        guard generation == expectedGeneration else { return false }
        cache.setObject(image, forKey: key as NSString, cost: pixelCost)
        return true
    }

    func store(_ image: NSImage, for key: String) {
        let gen = currentGeneration()
        _ = store(image, for: key, expectedGeneration: gen)
    }

    func clear() {
        lock.lock()
        generation &+= 1
        cache.removeAllObjects()
        lock.unlock()
    }
}

/// Cached remote image view that validates URL safety, reuses `RemoteImageCache`,
/// decodes image bytes off the main actor, clears stale images on item switch, and handles task cancellation cleanly.
struct CachedRemoteImageView: View {
    let urlString: String?
    let attachmentId: String?
    let altText: String
    var maxWidth: CGFloat = 560
    var maxHeight: CGFloat = 360
    var resolveRefreshURL: ((String) async -> URL?)? = nil

    @State private var image: NSImage?
    @State private var failed: Bool = false

    private var cacheKey: String {
        if let attachmentId, !attachmentId.isEmpty { return "att:\(attachmentId)" }
        return urlString ?? ""
    }

    var body: some View {
        Group {
            if let image {
                Image(nsImage: image)
                    .resizable()
                    .scaledToFit()
                    .frame(maxWidth: maxWidth, maxHeight: maxHeight)
                    .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            } else if failed {
                Label(altText.isEmpty ? "图片加载失败" : altText, systemImage: "photo")
                    .font(.system(size: 12))
                    .foregroundStyle(Theme.muted)
                    .padding(10)
                    .background(Theme.surfaceSubtle, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            } else {
                ProgressView().controlSize(.small).padding(12)
            }
        }
        .task(id: cacheKey) {
            await loadImage()
        }
    }

    private func loadImage() async {
        guard !cacheKey.isEmpty else {
            self.image = nil
            self.failed = true
            return
        }
        let expectedGeneration = RemoteImageCache.shared.currentGeneration()
        if let cached = RemoteImageCache.shared.image(for: cacheKey) {
            self.image = cached
            self.failed = false
            return
        }
        // Immediately clear previous article's image so stale images never linger during load or failure
        self.image = nil
        self.failed = false

        let key = cacheKey
        if let urlStr = urlString, let url = VitalProtocol.externalSafeURL(urlStr) {
            if await fetchAndCache(url: url, key: key, expectedGeneration: expectedGeneration) { return }
            if Task.isCancelled || RemoteImageCache.shared.currentGeneration() != expectedGeneration { return }
        }
        if let attachmentId, let resolver = resolveRefreshURL, let freshURL = await resolver(attachmentId) {
            if Task.isCancelled || RemoteImageCache.shared.currentGeneration() != expectedGeneration { return }
            if await fetchAndCache(url: freshURL, key: key, expectedGeneration: expectedGeneration) { return }
        }
        if !Task.isCancelled && RemoteImageCache.shared.currentGeneration() == expectedGeneration {
            self.failed = true
        }
    }

    private func fetchAndCache(url: URL, key: String, expectedGeneration: UInt64) async -> Bool {
        guard let cg = await BoundedImageDownloader.shared.fetchAndDecodeCGImage(url: url),
              !Task.isCancelled,
              RemoteImageCache.shared.currentGeneration() == expectedGeneration else {
            return false
        }
        let decoded = NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height))
        guard RemoteImageCache.shared.store(decoded, for: key, expectedGeneration: expectedGeneration) else {
            return false
        }
        self.image = decoded
        return true
    }
}

/// Lightweight native Markdown block renderer for Inbox reader & Report previews.
/// Supports standalone & inline `[[task:<uuid>]]` / `[[inbox:<uuid>]]` entity chips,
/// remote `https://` images, and Vital rehosted `/api/v1/uploads/<uuid>` images.
struct MarkdownDocumentView: View {
    let markdown: String
    var fontSize: CGFloat = 14.5
    var embeds: ReportEmbeds? = nil
    var assets: [InboxAsset]? = nil
    var resolveEntity: ((String, String) -> (title: String, isDone: Bool)?)? = nil
    var resolveUploadURL: ((String) async -> URL?)? = nil
    var onOpenEntity: ((String, String) -> Void)? = nil

    @State private var blockMemo = BlockMemo()

    private struct Block: Identifiable {
        enum Kind {
            case heading(Int, AttributedString)
            case quote(AttributedString)
            case bullet(AttributedString)
            case ordered(String, AttributedString)
            case checklist(Bool, AttributedString)
            case table(headers: [AttributedString], rows: [[AttributedString]])
            case code(String)
            case image(alt: String, url: String?, attachmentId: String?)
            case entity(kind: String, id: String)
            case paragraph(AttributedString)
            case divider
        }
        let id: Int
        let kind: Kind
    }

    private static let entityLineRegex = try? NSRegularExpression(
        pattern: #"^\[\[(task|inbox):([0-9a-fA-F-]{36})\]\]$"#,
        options: []
    )

    private static let entityInlineRegex = try? NSRegularExpression(
        pattern: #"\[\[(task|inbox):([0-9a-fA-F-]{36})\]\]"#,
        options: []
    )

    private static let imageLineRegex = try? NSRegularExpression(
        pattern: #"^!\[([^\]]*)\]\(((?:https?://|/api/v1/uploads/)[^)\s]+)\)$"#,
        options: []
    )

    private static let uploadPathRegex = try? NSRegularExpression(
        pattern: #"^/api/v1/uploads/([0-9a-fA-F-]{36})$"#,
        options: []
    )

    private static let orderedLineRegex = try? NSRegularExpression(
        pattern: #"^(\d+)\.\s+(.*)$"#,
        options: []
    )

    private static let checklistLineRegex = try? NSRegularExpression(
        pattern: #"^[-*+]\s+\[([ xX])\]\s+(.*)$"#,
        options: []
    )

    private final class ParsedBlocksBox: NSObject {
        let blocks: [Block]
        init(_ blocks: [Block]) { self.blocks = blocks }
    }

    /// O(1) sampled-hash cache key avoiding full-document `Data` copies and SHA-256 on every render.
    /// Both `hash` and `isEqual` operate strictly on raw UTF-8 bytes so the `NSObject` contract holds
    /// even for canonically equivalent NFC vs NFD strings.
    private final class MarkdownCacheKey: NSObject, @unchecked Sendable {
        let text: String
        private let cachedHash: Int

        init(_ text: String) {
            self.text = text
            self.cachedHash = Self.sampleHash(text)
        }

        private static func sampleHash(_ text: String) -> Int {
            var hasher = Hasher()
            let utf8 = text.utf8
            let count = utf8.count
            hasher.combine(count)
            if count <= 192 {
                let hashedContiguous: Bool = utf8.withContiguousStorageIfAvailable { buf in
                    for i in 0..<buf.count { hasher.combine(buf[i]) }
                    return true
                } ?? false
                if !hashedContiguous {
                    for b in utf8 { hasher.combine(b) }
                }
            } else {
                let hashedContiguous: Bool = utf8.withContiguousStorageIfAvailable { buf in
                    let n = buf.count
                    for i in 0..<64 { hasher.combine(buf[i]) }
                    let midStart = (n - 64) / 2
                    for i in midStart..<(midStart + 64) { hasher.combine(buf[i]) }
                    for i in (n - 64)..<n { hasher.combine(buf[i]) }
                    return true
                } ?? false
                if !hashedContiguous {
                    let headEnd = utf8.index(utf8.startIndex, offsetBy: 64)
                    let midStart = utf8.index(utf8.startIndex, offsetBy: (count - 64) / 2)
                    let midEnd = utf8.index(midStart, offsetBy: 64)
                    let tailStart = utf8.index(utf8.endIndex, offsetBy: -64)
                    for b in utf8[utf8.startIndex..<headEnd] { hasher.combine(b) }
                    for b in utf8[midStart..<midEnd] { hasher.combine(b) }
                    for b in utf8[tailStart..<utf8.endIndex] { hasher.combine(b) }
                }
            }
            return hasher.finalize()
        }

        override var hash: Int { cachedHash }

        override func isEqual(_ object: Any?) -> Bool {
            guard let other = object as? MarkdownCacheKey else { return false }
            if self === other { return true }
            guard cachedHash == other.cachedHash else { return false }
            let fastResult: Bool? = text.utf8.withContiguousStorageIfAvailable { bufA -> Bool? in
                other.text.utf8.withContiguousStorageIfAvailable { bufB -> Bool in
                    guard bufA.count == bufB.count else { return false }
                    if bufA.count == 0 || bufA.baseAddress == bufB.baseAddress { return true }
                    guard let ptrA = bufA.baseAddress, let ptrB = bufB.baseAddress else { return false }
                    return memcmp(ptrA, ptrB, bufA.count) == 0
                }
            } ?? nil
            if let fastResult { return fastResult }
            return text.utf8.elementsEqual(other.text.utf8)
        }
    }

    /// Per-view L1 memo so repeated `body` evaluations with the same String skip even `NSCache` locking.
    @MainActor
    private final class BlockMemo {
        private var hasValue = false
        private var generation: UInt64 = 0
        private var lastMarkdown: String = ""
        private var lastBlocks: [Block] = []

        func blocks(for markdown: String) -> [Block] {
            let currentGen = MarkdownDocumentView.cacheGeneration
            if hasValue && generation == currentGen && lastMarkdown == markdown {
                return lastBlocks
            }
            let resolved = MarkdownDocumentView.cachedBlocks(for: markdown)
            hasValue = true
            generation = currentGen
            lastMarkdown = markdown
            lastBlocks = resolved
            return resolved
        }
    }

    private static let maxCachedMarkdownBytes = 2 * 1024 * 1024

    @MainActor
    private static var cacheGeneration: UInt64 = 0

    @MainActor
    private static let blockCache: NSCache<MarkdownCacheKey, ParsedBlocksBox> = {
        let c = NSCache<MarkdownCacheKey, ParsedBlocksBox>()
        c.countLimit = 40
        c.totalCostLimit = 16 * 1024 * 1024
        return c
    }()

    @MainActor
    private(set) static var parseCountForTesting: Int = 0

    @MainActor
    static func clearCache() {
        cacheGeneration &+= 1
        blockCache.removeAllObjects()
    }

    @MainActor
    static func cachedBlockCountForTesting(for markdown: String) -> Int {
        cachedBlocks(for: markdown).count
    }

    private static func parseInline(_ raw: String) -> AttributedString {
        if let attr = try? AttributedString(markdown: raw, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)) {
            return attr
        }
        return AttributedString(raw)
    }

    @MainActor
    private static func cachedBlocks(for markdown: String) -> [Block] {
        let byteCount = markdown.utf8.count
        if byteCount > maxCachedMarkdownBytes {
            parseCountForTesting += 1
            return parseBlocks(from: markdown)
        }
        let key = MarkdownCacheKey(markdown)
        if let hit = blockCache.object(forKey: key) {
            return hit.blocks
        }
        let parsed = parseBlocks(from: markdown)
        parseCountForTesting += 1
        let cost = max(256, byteCount * 6)
        blockCache.setObject(ParsedBlocksBox(parsed), forKey: key, cost: cost)
        return parsed
    }

    private static func splitTableRow(_ line: String) -> [String] {
        var s = line.trimmingCharacters(in: .whitespaces)
        if s.hasPrefix("|") { s.removeFirst() }
        if s.hasSuffix("|") { s.removeLast() }
        return s.split(separator: "|", omittingEmptySubsequences: false)
            .map { $0.trimmingCharacters(in: .whitespaces) }
    }

    private static func isTableSeparator(_ line: String) -> Bool {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        guard trimmed.contains("|"), trimmed.contains("-") else { return false }
        let allowed = CharacterSet(charactersIn: "|-: ")
        return trimmed.unicodeScalars.allSatisfy { allowed.contains($0) }
    }

    private static func matchOrderedLine(_ line: String) -> (String, String)? {
        guard let re = orderedLineRegex else { return nil }
        let ns = line as NSString
        guard let m = re.firstMatch(in: line, range: NSRange(location: 0, length: ns.length)),
              m.numberOfRanges == 3 else { return nil }
        return (ns.substring(with: m.range(at: 1)), ns.substring(with: m.range(at: 2)))
    }

    static func parseChecklistLine(_ line: String) -> (checked: Bool, content: String)? {
        guard let re = checklistLineRegex else { return nil }
        let ns = line as NSString
        guard let m = re.firstMatch(in: line, range: NSRange(location: 0, length: ns.length)),
              m.numberOfRanges == 3 else { return nil }
        let marker = ns.substring(with: m.range(at: 1))
        let content = ns.substring(with: m.range(at: 2))
        return (checked: marker == "x" || marker == "X", content: content)
    }

    private static func parseBlocks(from markdown: String) -> [Block] {
        let lines = markdown.replacingOccurrences(of: "\r\n", with: "\n").split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        var result: [Block] = []
        var idx = 0
        var blockId = 0

        func appendInlineEntities(in text: String) {
            for (kind, id) in extractInlineEntities(text) {
                result.append(Block(id: blockId, kind: .entity(kind: kind, id: id)))
                blockId += 1
            }
        }

        while idx < lines.count {
            let line = lines[idx]
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty {
                idx += 1
                continue
            }
            if trimmed.hasPrefix("```") {
                idx += 1
                var codeLines: [String] = []
                while idx < lines.count && !lines[idx].trimmingCharacters(in: .whitespaces).hasPrefix("```") {
                    codeLines.append(lines[idx])
                    idx += 1
                }
                if idx < lines.count { idx += 1 }
                result.append(Block(id: blockId, kind: .code(codeLines.joined(separator: "\n"))))
                blockId += 1
                continue
            }
            if trimmed == "---" || trimmed == "***" {
                result.append(Block(id: blockId, kind: .divider))
                blockId += 1
                idx += 1
                continue
            }
            // Markdown pipe table (header + separator + data rows)
            if trimmed.contains("|"), idx + 1 < lines.count, isTableSeparator(lines[idx + 1]) {
                let headers = splitTableRow(trimmed).map(parseInline)
                idx += 2
                var rows: [[AttributedString]] = []
                while idx < lines.count {
                    let rowLine = lines[idx].trimmingCharacters(in: .whitespaces)
                    guard !rowLine.isEmpty, rowLine.contains("|") else { break }
                    rows.append(splitTableRow(rowLine).map(parseInline))
                    idx += 1
                }
                result.append(Block(id: blockId, kind: .table(headers: headers, rows: rows)))
                blockId += 1
                continue
            }
            if let entityMatch = matchEntityLine(trimmed) {
                result.append(Block(id: blockId, kind: .entity(kind: entityMatch.0, id: entityMatch.1)))
                blockId += 1
                idx += 1
                continue
            }
            if let imgMatch = matchImageLine(trimmed) {
                let attId = extractUploadAttachmentId(imgMatch.1)
                result.append(Block(id: blockId, kind: .image(alt: imgMatch.0, url: attId == nil ? imgMatch.1 : nil, attachmentId: attId)))
                blockId += 1
                idx += 1
                continue
            }
            if trimmed.hasPrefix("### ") {
                result.append(Block(id: blockId, kind: .heading(3, parseInline(String(trimmed.dropFirst(4))))))
                blockId += 1; idx += 1; continue
            }
            if trimmed.hasPrefix("## ") {
                result.append(Block(id: blockId, kind: .heading(2, parseInline(String(trimmed.dropFirst(3))))))
                blockId += 1; idx += 1; continue
            }
            if trimmed.hasPrefix("# ") {
                result.append(Block(id: blockId, kind: .heading(1, parseInline(String(trimmed.dropFirst(2))))))
                blockId += 1; idx += 1; continue
            }
            if trimmed.hasPrefix("> ") {
                let raw = String(trimmed.dropFirst(2))
                let cleaned = stripInlineEntityTokens(raw)
                if !cleaned.isEmpty {
                    result.append(Block(id: blockId, kind: .quote(parseInline(cleaned))))
                    blockId += 1
                }
                appendInlineEntities(in: raw)
                idx += 1; continue
            }
            if let item = parseChecklistLine(trimmed) {
                let raw = item.content
                let cleaned = stripInlineEntityTokens(raw)
                if !cleaned.isEmpty {
                    result.append(Block(id: blockId, kind: .checklist(item.checked, parseInline(cleaned))))
                    blockId += 1
                }
                appendInlineEntities(in: raw)
                idx += 1; continue
            }
            if trimmed.hasPrefix("- ") || trimmed.hasPrefix("* ") {
                let raw = String(trimmed.dropFirst(2))
                let cleaned = stripInlineEntityTokens(raw)
                if !cleaned.isEmpty {
                    result.append(Block(id: blockId, kind: .bullet(parseInline(cleaned))))
                    blockId += 1
                }
                appendInlineEntities(in: raw)
                idx += 1; continue
            }
            if let ord = matchOrderedLine(trimmed) {
                let cleaned = stripInlineEntityTokens(ord.1)
                if !cleaned.isEmpty {
                    result.append(Block(id: blockId, kind: .ordered(ord.0, parseInline(cleaned))))
                    blockId += 1
                }
                appendInlineEntities(in: ord.1)
                idx += 1; continue
            }

            var para: [String] = [line]
            idx += 1
            while idx < lines.count {
                let next = lines[idx].trimmingCharacters(in: .whitespaces)
                if next.isEmpty || next.hasPrefix("#") || next.hasPrefix("```") || next.hasPrefix("> ")
                    || next.hasPrefix("- ") || next.hasPrefix("* ") || next == "---"
                    || parseChecklistLine(next) != nil
                    || matchOrderedLine(next) != nil
                    || matchEntityLine(next) != nil || matchImageLine(next) != nil
                    || (next.contains("|") && idx + 1 < lines.count && isTableSeparator(lines[idx + 1])) {
                    break
                }
                para.append(lines[idx])
                idx += 1
            }
            let joined = para.joined(separator: "\n")
            let cleaned = stripInlineEntityTokens(joined)
            if !cleaned.isEmpty {
                result.append(Block(id: blockId, kind: .paragraph(parseInline(cleaned))))
                blockId += 1
            }
            appendInlineEntities(in: joined)
        }
        return result
    }

    private static func matchEntityLine(_ line: String) -> (String, String)? {
        guard let re = entityLineRegex else { return nil }
        let ns = line as NSString
        guard let match = re.firstMatch(in: line, range: NSRange(location: 0, length: ns.length)),
              match.numberOfRanges == 3 else { return nil }
        return (ns.substring(with: match.range(at: 1)).lowercased(), ns.substring(with: match.range(at: 2)).lowercased())
    }

    private static func extractInlineEntities(_ text: String) -> [(String, String)] {
        guard let re = entityInlineRegex else { return [] }
        let ns = text as NSString
        return re.matches(in: text, range: NSRange(location: 0, length: ns.length)).compactMap { m in
            guard m.numberOfRanges == 3 else { return nil }
            return (ns.substring(with: m.range(at: 1)).lowercased(), ns.substring(with: m.range(at: 2)).lowercased())
        }
    }

    private static func stripInlineEntityTokens(_ text: String) -> String {
        guard let re = entityInlineRegex else { return text }
        let ns = text as NSString
        let replaced = re.stringByReplacingMatches(in: text, range: NSRange(location: 0, length: ns.length), withTemplate: "")
        return replaced.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func matchImageLine(_ line: String) -> (String, String)? {
        guard let re = imageLineRegex else { return nil }
        let ns = line as NSString
        guard let match = re.firstMatch(in: line, range: NSRange(location: 0, length: ns.length)),
              match.numberOfRanges == 3 else { return nil }
        return (ns.substring(with: match.range(at: 1)), ns.substring(with: match.range(at: 2)))
    }

    private static func extractUploadAttachmentId(_ rawPath: String) -> String? {
        guard let re = uploadPathRegex else { return nil }
        let ns = rawPath as NSString
        guard let match = re.firstMatch(in: rawPath, range: NSRange(location: 0, length: ns.length)),
              match.numberOfRanges == 2 else { return nil }
        return ns.substring(with: match.range(at: 1)).lowercased()
    }

    private func resolvedAssetURLString(attachmentId: String?) -> String? {
        guard let attachmentId, let assets else { return nil }
        return assets.first(where: { $0.attachmentId.lowercased() == attachmentId })?.url
    }

    var body: some View {
        let parsedBlocks = blockMemo.blocks(for: markdown)
        LazyVStack(alignment: .leading, spacing: 10) {
            ForEach(parsedBlocks) { block in
                switch block.kind {
                case .heading(let level, let attr):
                    Text(attr)
                        .font(.system(size: level == 1 ? fontSize + 6 : (level == 2 ? fontSize + 3.5 : fontSize + 1.5), weight: .bold))
                        .foregroundStyle(Theme.ink)
                        .padding(.top, level == 1 ? 8 : 4)
                case .quote(let attr):
                    HStack(alignment: .top, spacing: 10) {
                        RoundedRectangle(cornerRadius: 1.5, style: .continuous)
                            .fill(Theme.accent.opacity(0.65))
                            .frame(width: 3)
                        Text(attr)
                            .font(.system(size: fontSize))
                            .foregroundStyle(Theme.muted)
                            .lineSpacing(4.5)
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 9)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Theme.surfaceSubtle, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                case .bullet(let attr):
                    HStack(alignment: .top, spacing: 8) {
                        Text("•")
                            .font(.system(size: fontSize, weight: .bold))
                            .foregroundStyle(Theme.accent)
                        Text(attr)
                            .font(.system(size: fontSize))
                            .foregroundStyle(Theme.ink)
                            .lineSpacing(4.5)
                    }
                case .ordered(let num, let attr):
                    HStack(alignment: .top, spacing: 8) {
                        Text("\(num).")
                            .font(.system(size: fontSize - 0.5, weight: .semibold).monospacedDigit())
                            .foregroundStyle(Theme.accent)
                            .frame(minWidth: 20, alignment: .trailing)
                        Text(attr)
                            .font(.system(size: fontSize))
                            .foregroundStyle(Theme.ink)
                            .lineSpacing(4.5)
                    }
                case .checklist(let checked, let attr):
                    HStack(alignment: .top, spacing: 8) {
                        Image(systemName: checked ? "checkmark.square.fill" : "square")
                            .font(.system(size: fontSize - 0.5))
                            .foregroundStyle(checked ? Theme.accent : Theme.tertiary)
                            .padding(.top, 2)
                        Text(attr)
                            .font(.system(size: fontSize))
                            .strikethrough(checked)
                            .foregroundStyle(checked ? Theme.muted : Theme.ink)
                            .lineSpacing(4.5)
                    }
                case .table(let headers, let rows):
                    ScrollView(.horizontal, showsIndicators: false) {
                        VStack(alignment: .leading, spacing: 0) {
                            HStack(spacing: 0) {
                                ForEach(Array(headers.enumerated()), id: \.offset) { _, h in
                                    Text(h)
                                        .font(.system(size: fontSize - 1, weight: .semibold))
                                        .foregroundStyle(Theme.ink)
                                        .padding(.horizontal, 10)
                                        .padding(.vertical, 6)
                                        .frame(minWidth: 96, alignment: .leading)
                                }
                            }
                            .background(Theme.surfaceSubtle)
                            ForEach(Array(rows.enumerated()), id: \.offset) { rIdx, row in
                                VitalDivider(style: .grid)
                                HStack(spacing: 0) {
                                    ForEach(Array(row.enumerated()), id: \.offset) { _, cell in
                                        Text(cell)
                                            .font(.system(size: fontSize - 1))
                                            .foregroundStyle(Theme.ink)
                                            .padding(.horizontal, 10)
                                            .padding(.vertical, 6)
                                            .frame(minWidth: 96, alignment: .leading)
                                    }
                                }
                                .background(rIdx % 2 == 1 ? Theme.surfaceSubtle.opacity(0.45) : Color.clear)
                            }
                        }
                        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Theme.lineSubtle, lineWidth: 0.5))
                        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                    }
                case .entity(let kind, let id):
                    entityChip(kind: kind, id: id)
                case .image(let alt, let directURL, let attId):
                    let urlStr = directURL ?? resolvedAssetURLString(attachmentId: attId)
                    VStack(alignment: .leading, spacing: 4) {
                        CachedRemoteImageView(
                            urlString: urlStr,
                            attachmentId: attId,
                            altText: alt,
                            resolveRefreshURL: resolveUploadURL
                        )
                        if !alt.isEmpty {
                            Text(alt)
                                .font(.system(size: 11.5))
                                .foregroundStyle(Theme.tertiary)
                        }
                    }
                case .code(let code):
                    ScrollView(.horizontal, showsIndicators: false) {
                        Text(code)
                            .font(.system(size: max(12, fontSize - 1.5), design: .monospaced))
                            .foregroundStyle(Theme.ink)
                            .textSelection(.enabled)
                            .padding(12)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Theme.surfaceSubtle, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                case .divider:
                    Rectangle()
                        .fill(Theme.paneSeparator)
                        .frame(height: 1)
                        .padding(.vertical, 6)
                case .paragraph(let attr):
                    Text(attr)
                        .font(.system(size: fontSize))
                        .foregroundStyle(Theme.ink)
                        .lineSpacing(5)
                }
            }
        }
        .textSelection(.enabled)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder
    private func entityChip(kind: String, id: String) -> some View {
        let resolved: (title: String, isDone: Bool)? = {
            if kind == "task", let t = embeds?.tasks[id] {
                return (t.title, t.status == .done)
            }
            if kind == "inbox", let i = embeds?.inbox[id] {
                return (i.title, false)
            }
            return resolveEntity?(kind, id)
        }()
        let resolvedTitle = resolved?.title ?? "\(kind == "task" ? "任务" : "收集") #\(id.prefix(8))"
        let icon: String = {
            if kind == "task" {
                return (resolved?.isDone == true) ? "checkmark.circle.fill" : "circle"
            }
            return "doc.text"
        }()

        Button {
            onOpenEntity?(kind, id)
        } label: {
            HStack(spacing: 7) {
                Image(systemName: icon)
                    .font(.system(size: 12.5))
                    .foregroundStyle(Theme.accent)
                Text(resolvedTitle)
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(Theme.ink)
                    .lineLimit(1)
                Spacer(minLength: 4)
                Text(kind == "task" ? "待办引用" : "收集引用")
                    .font(.system(size: 10.5))
                    .foregroundStyle(Theme.tertiary)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .background(Theme.selected, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
        }
        .buttonStyle(.plain)
    }
}

struct ToastBanner: Equatable {
    let id = UUID()
    let message: String
    let isError: Bool
    let actionLabel: String?
    let onAction: (() -> Void)?

    static func == (lhs: ToastBanner, rhs: ToastBanner) -> Bool {
        lhs.id == rhs.id
    }
}

struct ToastBannerView: View {
    let toast: ToastBanner
    let onDismiss: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: toast.isError ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                .foregroundStyle(toast.isError ? Theme.danger : Theme.accent)
            Text(toast.message)
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(Theme.ink)
                .lineLimit(2)
            if let label = toast.actionLabel, let action = toast.onAction {
                Button(label) {
                    action()
                    onDismiss()
                }
                .buttonStyle(VitalSecondaryButtonStyle(compact: true))
            }
            Button {
                onDismiss()
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(Theme.muted)
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(Theme.surface)
                .shadow(color: .black.opacity(0.12), radius: 14, x: 0, y: 6)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(toast.isError ? Theme.danger.opacity(0.35) : Theme.cardEdge, lineWidth: toast.isError ? 1 : 0.5)
        )
    }
}
