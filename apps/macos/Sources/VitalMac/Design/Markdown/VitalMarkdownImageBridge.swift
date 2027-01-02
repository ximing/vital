import AppKit
import MarkdownEngine
import Observation

// MARK: - Embedded Image Bridge (`![alt](url)` & `/api/v1/uploads/<uuid>`)

/// Bridges `MarkdownEngine`'s synchronous `EmbeddedImageProvider` to Vital's bounded background
/// image downloader and `RemoteImageCache`, triggering a live re-render when an async image arrives.
/// Pins the current document's loaded images in a bounded per-editor cache (960px decode) so notes
/// with many photos never thrash `RemoteImageCache` in an infinite download-and-restyle loop.
@MainActor
@Observable
final class VitalMarkdownImageBridge {
    private(set) var revision: Int = 0

    private nonisolated static let editorImageMaxPixelSize: CGFloat = 960
    private nonisolated static let maxPinnedImages = 32

    private final class LockBox: @unchecked Sendable {
        private let lock = NSLock()
        private var activeDocumentId: String?
        private var pinnedGeneration: UInt64 = 0
        private var pinnedImages: [String: NSImage] = [:]
        private var pinnedOrder: [String] = []
        private var evictedKeys = Set<String>()
        private var inFlight = Set<String>()
        private var failed = Set<String>()
        private var activeTokens: [String: UUID] = [:]
        private var tasks: [String: (id: UUID, task: Task<Void, Never>)] = [:]

        var pinnedCount: Int {
            lock.lock()
            defer { lock.unlock() }
            return pinnedImages.count
        }

        private func resetPinnedIfGenerationChangedLocked(_ generation: UInt64) {
            if pinnedGeneration != generation {
                pinnedGeneration = generation
                pinnedImages.removeAll()
                pinnedOrder.removeAll()
                evictedKeys.removeAll()
            }
        }

        private func insertPinnedLocked(_ image: NSImage, forKey key: String) {
            if pinnedImages[key] != nil {
                pinnedImages[key] = image
                return
            }
            while pinnedOrder.count >= VitalMarkdownImageBridge.maxPinnedImages {
                let oldest = pinnedOrder.removeFirst()
                pinnedImages.removeValue(forKey: oldest)
                evictedKeys.insert(oldest)
            }
            pinnedImages[key] = image
            pinnedOrder.append(key)
        }

        func switchDocumentIfNeeded(_ documentId: String) {
            let tasksToCancel: [Task<Void, Never>]
            lock.lock()
            if activeDocumentId == nil {
                activeDocumentId = documentId
                lock.unlock()
                return
            }
            if activeDocumentId == documentId {
                lock.unlock()
                return
            }
            activeDocumentId = documentId
            tasksToCancel = Array(tasks.values.map(\.task))
            tasks.removeAll()
            activeTokens.removeAll()
            inFlight.removeAll()
            failed.removeAll()
            pinnedImages.removeAll()
            pinnedOrder.removeAll()
            evictedKeys.removeAll()
            lock.unlock()
            for task in tasksToCancel {
                task.cancel()
            }
        }

        func consumeResetRevisionNeeded(for nextDocumentId: String?) -> Bool {
            let tasksToCancel: [Task<Void, Never>]
            let hadContent: Bool
            lock.lock()
            if let nextDocumentId, activeDocumentId == nextDocumentId {
                // Already switched in `makeProvider(documentId:)` before `updateNSView`'s `isNodeSwitch` rebuild;
                // do not bump `revision` a second time or MarkdownEngine will run a redundant full restyle + layout.
                lock.unlock()
                return false
            }
            hadContent = !pinnedImages.isEmpty || !tasks.isEmpty || !failed.isEmpty || !evictedKeys.isEmpty
            activeDocumentId = nextDocumentId
            tasksToCancel = Array(tasks.values.map(\.task))
            tasks.removeAll()
            activeTokens.removeAll()
            inFlight.removeAll()
            failed.removeAll()
            pinnedImages.removeAll()
            pinnedOrder.removeAll()
            evictedKeys.removeAll()
            lock.unlock()
            for task in tasksToCancel {
                task.cancel()
            }
            return hadContent
        }

        func pinnedImage(forKey key: String, generation: UInt64) -> NSImage? {
            lock.lock()
            defer { lock.unlock() }
            resetPinnedIfGenerationChangedLocked(generation)
            return pinnedImages[key]
        }

        func pinIfAllowed(_ image: NSImage, forKey key: String, generation: UInt64) {
            lock.lock()
            defer { lock.unlock() }
            resetPinnedIfGenerationChangedLocked(generation)
            guard !evictedKeys.contains(key) else { return }
            insertPinnedLocked(image, forKey: key)
        }

        func pinOnSuccess(_ image: NSImage, forKey key: String, token: UUID, generation: UInt64) -> Bool {
            lock.lock()
            defer { lock.unlock() }
            guard activeTokens[key] == token else { return false }
            resetPinnedIfGenerationChangedLocked(generation)
            evictedKeys.remove(key)
            insertPinnedLocked(image, forKey: key)
            return true
        }

        /// Atomically reserves `key` as in-flight if it is not already in-flight, failed, or evicted.
        func beginInFlight(key: String) -> UUID? {
            lock.lock()
            defer { lock.unlock() }
            guard !inFlight.contains(key), !failed.contains(key), !evictedKeys.contains(key) else { return nil }
            let token = UUID()
            inFlight.insert(key)
            activeTokens[key] = token
            return token
        }

        func storeTask(_ task: Task<Void, Never>, forKey key: String, token: UUID) {
            lock.lock()
            guard activeTokens[key] == token else {
                lock.unlock()
                task.cancel()
                return
            }
            tasks[key] = (id: token, task: task)
            lock.unlock()
        }

        func finish(key: String, token: UUID, didFail: Bool) {
            lock.lock()
            defer { lock.unlock() }
            guard activeTokens[key] == token else { return }
            activeTokens.removeValue(forKey: key)
            if let existing = tasks[key], existing.id == token {
                tasks.removeValue(forKey: key)
            }
            inFlight.remove(key)
            if didFail {
                failed.insert(key)
            }
        }

        func resetFailures() -> Bool {
            lock.lock()
            defer { lock.unlock() }
            guard !failed.isEmpty || !evictedKeys.isEmpty else { return false }
            failed.removeAll()
            evictedKeys.removeAll()
            return true
        }

        func cancelAll() {
            lock.lock()
            let active = Array(tasks.values.map(\.task))
            tasks.removeAll()
            activeTokens.removeAll()
            inFlight.removeAll()
            failed.removeAll()
            pinnedImages.removeAll()
            pinnedOrder.removeAll()
            evictedKeys.removeAll()
            lock.unlock()
            for task in active {
                task.cancel()
            }
        }
    }

    @ObservationIgnored private let state = LockBox()
    @ObservationIgnored private var latestResolveUploadURL: ((String) async -> URL?)?

    var pinnedCount: Int {
        state.pinnedCount
    }

    nonisolated static func uploadAttachmentId(from urlString: String) -> String? {
        VitalEntitySyntax.uploadId(from: urlString)
    }

    nonisolated static func cacheKey(for rawURL: String) -> (key: String, attachmentId: String?)? {
        let trimmed = rawURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        if let attId = uploadAttachmentId(from: trimmed) {
            return ("att:\(attId)", attId)
        }
        if let url = VitalProtocol.externalSafeURL(trimmed),
           BoundedImageDownloader.isAllowedImageURL(url) {
            return (trimmed, nil)
        }
        return nil
    }

    func makeProvider(
        documentId: String? = nil,
        resolveUploadURL: ((String) async -> URL?)?
    ) -> VitalEmbeddedImageProvider {
        latestResolveUploadURL = resolveUploadURL
        if let documentId {
            state.switchDocumentIfNeeded(documentId)
        }
        let state = self.state
        return VitalEmbeddedImageProvider(
            revision: revision,
            lookup: { [weak self] rawURL in
                guard let resolved = Self.cacheKey(for: rawURL) else { return nil }
                let currentGen = RemoteImageCache.shared.currentGeneration()
                if let pinned = state.pinnedImage(forKey: resolved.key, generation: currentGen) {
                    return pinned
                }
                if let cached = RemoteImageCache.shared.cachedImageSync(for: resolved.key) {
                    state.pinIfAllowed(cached, forKey: resolved.key, generation: currentGen)
                    return cached
                }
                // Synchronous lock-guarded check prevents per-keystroke Task spam and eviction loops.
                guard let token = state.beginInFlight(key: resolved.key) else {
                    return nil
                }
                let expectedGen = currentGen
                let task = Task { @MainActor [weak self] in
                    var didFail = false
                    defer {
                        state.finish(key: resolved.key, token: token, didFail: didFail && !Task.isCancelled)
                    }
                    guard !Task.isCancelled,
                          RemoteImageCache.shared.currentGeneration() == expectedGen else {
                        return
                    }
                    if let cached = RemoteImageCache.shared.cachedImageSync(for: resolved.key) {
                        if RemoteImageCache.shared.currentGeneration() == expectedGen,
                           state.pinOnSuccess(cached, forKey: resolved.key, token: token, generation: expectedGen) {
                            self?.revision &+= 1
                        }
                        return
                    }
                    let resolver = self?.latestResolveUploadURL ?? resolveUploadURL
                    let isFirstPartyUpload = (resolved.attachmentId != nil)
                    let targetURL: URL?
                    if let attachmentId = resolved.attachmentId, let resolver {
                        targetURL = await resolver(attachmentId)
                    } else {
                        targetURL = VitalProtocol.externalSafeURL(rawURL)
                    }
                    guard !Task.isCancelled,
                          RemoteImageCache.shared.currentGeneration() == expectedGen,
                          let url = targetURL else {
                        if !Task.isCancelled && RemoteImageCache.shared.currentGeneration() == expectedGen {
                            didFail = true
                        }
                        return
                    }
                    guard let image = await BoundedImageDownloader.fetchAndDecodeImage(
                        url: url,
                        maxPixelSize: Self.editorImageMaxPixelSize,
                        allowPrivateNetwork: isFirstPartyUpload,
                        allowLoopbackHTTP: isFirstPartyUpload
                    ),
                          !Task.isCancelled,
                          RemoteImageCache.shared.currentGeneration() == expectedGen else {
                        if !Task.isCancelled && RemoteImageCache.shared.currentGeneration() == expectedGen {
                            didFail = true
                        }
                        return
                    }
                    let stored = RemoteImageCache.shared.store(
                        image,
                        for: resolved.key,
                        expectedGeneration: expectedGen
                    )
                    if stored && state.pinOnSuccess(image, forKey: resolved.key, token: token, generation: expectedGen) {
                        self?.revision &+= 1
                    }
                }
                state.storeTask(task, forKey: resolved.key, token: token)
                return nil
            }
        )
    }

    func resetForDocumentChange(to nextDocumentId: String? = nil) {
        if state.consumeResetRevisionNeeded(for: nextDocumentId) {
            revision &+= 1
        }
    }

    func resetFailures() {
        if state.resetFailures() {
            revision &+= 1
        }
    }

    func cancelAll() {
        state.cancelAll()
    }

    deinit {
        state.cancelAll()
    }
}

struct VitalEmbeddedImageProvider: EmbeddedImageProvider, @unchecked Sendable {
    let revision: Int
    let lookup: (String) -> NSImage?

    func image(for reference: EmbeddedImageRequest) -> NSImage? {
        lookup(reference.name)
    }

    func fingerprint() -> AnyHashable {
        revision
    }
}
