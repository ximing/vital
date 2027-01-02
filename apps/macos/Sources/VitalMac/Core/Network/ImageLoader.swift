import AppKit
import Darwin
import ImageIO

/// Non-isolated streaming image downloader & decoder running completely off `@MainActor`.
/// Enforces:
/// - `https://` for external images (allowing `http://` ONLY when `allowLoopbackHTTP == true` and host is loopback),
/// - zero HTTPS -> HTTP redirect downgrades,
/// - maximum 5 HTTP redirect hops,
/// - SSRF / private-network blocking (loopback, link-local, RFC1918, IPv6 ULA, `.local`) for external images,
/// - hard 16 MB byte limit in both `didReceive response:` and chunked `didReceive data:`,
/// - decompression-bomb protection (`<= 32_768` px per side and `<= 67_108_864` total pixels for downsampled thumbnail decode; `<= 8192` px per side and `<= 33_554_432` total pixels before any full-image decode fallback),
/// - immediate cancellation on Swift `Task` cancellation.
final class BoundedImageDownloader: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    static let shared = BoundedImageDownloader()
    static let maxBytes = 16 * 1024 * 1024
    static let maxRedirects = 5
    static let maxDecodedDimension = 8192
    static let maxDecodedPixels = 33_554_432
    static let maxThumbnailDimension = 32_768
    static let maxThumbnailPixels = 67_108_864

    private final class ActiveDownload {
        let maxBytes: Int
        let allowPrivateNetwork: Bool
        let allowLoopbackHTTP: Bool
        var sawHTTPS: Bool
        var redirectCount: Int = 0
        var data = Data()
        var continuation: CheckedContinuation<Data?, Never>?
        var finished = false

        init(
            maxBytes: Int,
            allowPrivateNetwork: Bool,
            allowLoopbackHTTP: Bool,
            sawHTTPS: Bool,
            continuation: CheckedContinuation<Data?, Never>
        ) {
            self.maxBytes = maxBytes
            self.allowPrivateNetwork = allowPrivateNetwork
            self.allowLoopbackHTTP = allowLoopbackHTTP
            self.sawHTTPS = sawHTTPS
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

    // MARK: - URL Policy (SSRF & Scheme Downgrade Protection)

    static func isAllowedImageURL(
        _ url: URL,
        allowPrivateNetwork: Bool = false,
        allowLoopbackHTTP: Bool = false,
        disallowHTTPDowngrade: Bool = false
    ) -> Bool {
        guard let scheme = url.scheme?.lowercased(),
              scheme == "https" || scheme == "http" else {
            return false
        }
        if disallowHTTPDowngrade && scheme != "https" {
            return false
        }
        guard let rawHost = url.host, !rawHost.isEmpty else {
            return false
        }
        let host = normalizeHost(rawHost)
        guard !host.isEmpty else { return false }

        if scheme == "http" {
            return allowLoopbackHTTP && isLoopbackHost(host)
        }

        // scheme == "https"
        if allowPrivateNetwork {
            return true
        }
        if allowLoopbackHTTP && isLoopbackHost(host) {
            return true
        }
        return !isRestrictedPrivateOrLocalHost(host)
    }

    private static func normalizeHost(_ raw: String) -> String {
        var host = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if host.hasPrefix("[") && host.hasSuffix("]") && host.count >= 2 {
            host = String(host.dropFirst().dropLast())
        }
        if let zoneIdx = host.firstIndex(of: "%") {
            host = String(host[..<zoneIdx])
        }
        while host.hasSuffix(".") {
            host.removeLast()
        }
        return host
    }

    private static func isLoopbackHost(_ normalizedHost: String) -> Bool {
        if normalizedHost == "localhost" || normalizedHost == "127.0.0.1" || normalizedHost == "::1" {
            return true
        }
        var addr6 = in6_addr()
        if inet_pton(AF_INET6, normalizedHost, &addr6) == 1 {
            let bytes = withUnsafeBytes(of: &addr6) { Array($0) }
            if bytes.count == 16 && bytes[0..<15].allSatisfy({ $0 == 0 }) && bytes[15] == 1 {
                return true
            }
        }
        return false
    }

    private static func isRestrictedPrivateOrLocalHost(_ normalizedHost: String) -> Bool {
        if normalizedHost == "localhost"
            || normalizedHost.hasSuffix(".localhost")
            || normalizedHost == "local"
            || normalizedHost.hasSuffix(".local") {
            return true
        }

        // IPv4 literal check (inet_aton also catches decimal/octal/hex/shorthand forms like 127.1 or 0x7f000001).
        var addr4 = in_addr()
        if inet_pton(AF_INET, normalizedHost, &addr4) == 1 || inet_aton(normalizedHost, &addr4) != 0 {
            return isRestrictedIPv4(UInt32(bigEndian: addr4.s_addr))
        }

        // IPv6 literal check (loopback ::1, unspecified ::, link-local fe80::/10, ULA fc00::/7, IPv4-mapped).
        var addr6 = in6_addr()
        if inet_pton(AF_INET6, normalizedHost, &addr6) == 1 {
            let b = withUnsafeBytes(of: &addr6) { Array($0) }
            guard b.count == 16 else { return true }
            // Unspecified ::
            if b.allSatisfy({ $0 == 0 }) { return true }
            // Loopback ::1
            if b[0..<15].allSatisfy({ $0 == 0 }) && b[15] == 1 { return true }
            // Link-local fe80::/10 (fe80..febf)
            if b[0] == 0xFE && (b[1] & 0xC0) == 0x80 { return true }
            // Unique Local Address (ULA) fc00::/7 (fc00..fdff)
            if (b[0] & 0xFE) == 0xFC { return true }
            // Multicast ff00::/8
            if b[0] == 0xFF { return true }
            // IPv4-mapped ::ffff:a.b.c.d
            if b[0..<10].allSatisfy({ $0 == 0 }) && b[10] == 0xFF && b[11] == 0xFF {
                let mapped = (UInt32(b[12]) << 24) | (UInt32(b[13]) << 16) | (UInt32(b[14]) << 8) | UInt32(b[15])
                return isRestrictedIPv4(mapped)
            }
            // Deprecated IPv4-compatible ::a.b.c.d
            if b[0..<12].allSatisfy({ $0 == 0 }) {
                let mapped = (UInt32(b[12]) << 24) | (UInt32(b[13]) << 16) | (UInt32(b[14]) << 8) | UInt32(b[15])
                return isRestrictedIPv4(mapped)
            }
            // NAT64 well-known prefix 64:ff9b::/96
            if b[0] == 0x00 && b[1] == 0x64 && b[2] == 0xFF && b[3] == 0x9B && b[4..<12].allSatisfy({ $0 == 0 }) {
                let mapped = (UInt32(b[12]) << 24) | (UInt32(b[13]) << 16) | (UInt32(b[14]) << 8) | UInt32(b[15])
                return isRestrictedIPv4(mapped)
            }
        }

        return false
    }

    private static func isRestrictedIPv4(_ ip: UInt32) -> Bool {
        // 0.0.0.0/8 (this network / routes to localhost on macOS)
        if (ip & 0xFF00_0000) == 0x0000_0000 { return true }
        // 10.0.0.0/8 (RFC1918)
        if (ip & 0xFF00_0000) == 0x0A00_0000 { return true }
        // 100.64.0.0/10 (RFC6598 CGNAT)
        if (ip & 0xFFC0_0000) == 0x6440_0000 { return true }
        // 127.0.0.0/8 (Loopback)
        if (ip & 0xFF00_0000) == 0x7F00_0000 { return true }
        // 169.254.0.0/16 (Link-local / cloud metadata)
        if (ip & 0xFFFF_0000) == 0xA9FE_0000 { return true }
        // 172.16.0.0/12 (RFC1918: 172.16.0.0 - 172.31.255.255)
        if (ip & 0xFFF0_0000) == 0xAC10_0000 { return true }
        // 192.168.0.0/16 (RFC1918)
        if (ip & 0xFFFF_0000) == 0xC0A8_0000 { return true }
        // 224.0.0.0/4 (Multicast) & 240.0.0.0/4 (Reserved / Broadcast)
        if (ip & 0xE000_0000) == 0xE000_0000 { return true }
        return false
    }

    // MARK: - Session & Fetch API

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
        maxPixelSize: CGFloat = 1600,
        allowPrivateNetwork: Bool = false,
        allowLoopbackHTTP: Bool = false
    ) async -> CGImage? {
        guard !Task.isCancelled else { return nil }
        guard Self.isAllowedImageURL(
            url,
            allowPrivateNetwork: allowPrivateNetwork,
            allowLoopbackHTTP: allowLoopbackHTTP,
            disallowHTTPDowngrade: false
        ) else {
            return nil
        }
        guard let data = await downloadData(
            url: url,
            maxBytes: maxBytes,
            allowPrivateNetwork: allowPrivateNetwork,
            allowLoopbackHTTP: allowLoopbackHTTP
        ),
              !Task.isCancelled,
              !data.isEmpty else {
            return nil
        }
        return Self.decodeCGImage(data: data, maxPixelSize: maxPixelSize)
    }

    static func fetchAndDecodeCGImage(
        url: URL,
        maxBytes: Int = BoundedImageDownloader.maxBytes,
        maxPixelSize: CGFloat = 1600,
        allowPrivateNetwork: Bool = false,
        allowLoopbackHTTP: Bool = false
    ) async -> CGImage? {
        await shared.fetchAndDecodeCGImage(
            url: url,
            maxBytes: maxBytes,
            maxPixelSize: maxPixelSize,
            allowPrivateNetwork: allowPrivateNetwork,
            allowLoopbackHTTP: allowLoopbackHTTP
        )
    }

    /// Shared hardened download & decode helper returning an `NSImage` on `@MainActor`
    /// (used by both `CachedRemoteImageView` and `VitalMarkdownImageBridge`).
    @MainActor
    static func fetchAndDecodeImage(
        url: URL,
        maxBytes: Int = BoundedImageDownloader.maxBytes,
        maxPixelSize: CGFloat = 1600,
        allowPrivateNetwork: Bool = false,
        allowLoopbackHTTP: Bool = false
    ) async -> NSImage? {
        guard let cg = await shared.fetchAndDecodeCGImage(
            url: url,
            maxBytes: maxBytes,
            maxPixelSize: maxPixelSize,
            allowPrivateNetwork: allowPrivateNetwork,
            allowLoopbackHTTP: allowLoopbackHTTP
        ) else {
            return nil
        }
        return NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height))
    }

    static func decodeCGImage(data: Data, maxPixelSize: CGFloat = 1600) -> CGImage? {
        guard !data.isEmpty,
              let src = CGImageSourceCreateWithData(data as CFData, nil) else {
            return nil
        }
        // Inspect header pixel dimensions before decoding to defend against decompression bombs.
        // Allow higher source bounds (e.g. 48MP photos 8064x6048, tall scrolling screenshots 1170x10000)
        // for downsampled thumbnail decode while keeping stricter bounds on the full-image fallback.
        let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any]
        let width = (props?[kCGImagePropertyPixelWidth] as? NSNumber)?.intValue
        let height = (props?[kCGImagePropertyPixelHeight] as? NSNumber)?.intValue
        let dimensionsWithinBounds: Bool
        if let w = width, let h = height {
            guard w > 0, h > 0,
                  w <= maxThumbnailDimension,
                  h <= maxThumbnailDimension else {
                return nil
            }
            let totalPixels = Int64(w) * Int64(h)
            guard totalPixels <= Int64(maxThumbnailPixels) else {
                return nil
            }
            dimensionsWithinBounds = (
                w <= maxDecodedDimension
                    && h <= maxDecodedDimension
                    && totalPixels <= Int64(maxDecodedPixels)
            )
        } else {
            dimensionsWithinBounds = false
        }

        let clampedMaxPixel = min(maxDecodedDimension, max(64, Int(maxPixelSize.rounded())))
        let opts: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: clampedMaxPixel,
        ]
        if let thumb = CGImageSourceCreateThumbnailAtIndex(src, 0, opts as CFDictionary) {
            return thumb
        }
        // Never fall back to an unbounded full-image decode unless metadata confirmed safe pixel bounds.
        guard dimensionsWithinBounds else { return nil }
        return CGImageSourceCreateImageAtIndex(src, 0, nil)
    }

    private func downloadData(
        url: URL,
        maxBytes: Int,
        allowPrivateNetwork: Bool,
        allowLoopbackHTTP: Bool
    ) async -> Data? {
        if Task.isCancelled { return nil }
        let cancelBox = CancellationBox()
        let session = getSession()
        let initialIsHTTPS = (url.scheme?.lowercased() == "https")
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                let task = session.dataTask(with: URLRequest(url: url))
                let taskId = task.taskIdentifier
                let entry = ActiveDownload(
                    maxBytes: maxBytes,
                    allowPrivateNetwork: allowPrivateNetwork,
                    allowLoopbackHTTP: allowLoopbackHTTP,
                    sawHTTPS: initialIsHTTPS,
                    continuation: continuation
                )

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

    // MARK: - URLSessionDataDelegate

    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping (URLRequest?) -> Void
    ) {
        let taskId = task.taskIdentifier
        var allowed = false

        lock.lock()
        if let entry = downloads[taskId], !entry.finished {
            entry.redirectCount += 1
            if entry.redirectCount <= Self.maxRedirects,
               let nextURL = request.url,
               Self.isAllowedImageURL(
                   nextURL,
                   allowPrivateNetwork: entry.allowPrivateNetwork,
                   allowLoopbackHTTP: entry.allowLoopbackHTTP,
                   disallowHTTPDowngrade: entry.sawHTTPS
               ) {
                if nextURL.scheme?.lowercased() == "https" {
                    entry.sawHTTPS = true
                }
                allowed = true
            }
        }
        lock.unlock()

        if allowed {
            completionHandler(request)
        } else {
            task.cancel()
            completionHandler(nil)
            finishDownload(taskId: taskId, result: nil)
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
