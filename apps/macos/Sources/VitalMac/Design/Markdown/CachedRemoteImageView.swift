import AppKit
import SwiftUI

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
        let isFirstParty = (attachmentId != nil && !(attachmentId ?? "").isEmpty)
        if let urlStr = urlString, let url = VitalProtocol.externalSafeURL(urlStr) {
            if await fetchAndCache(
                url: url,
                key: key,
                expectedGeneration: expectedGeneration,
                allowPrivateNetwork: isFirstParty,
                allowLoopbackHTTP: isFirstParty
            ) { return }
            if Task.isCancelled || RemoteImageCache.shared.currentGeneration() != expectedGeneration { return }
        }
        if let attachmentId, let resolver = resolveRefreshURL, let freshURL = await resolver(attachmentId) {
            if Task.isCancelled || RemoteImageCache.shared.currentGeneration() != expectedGeneration { return }
            if await fetchAndCache(
                url: freshURL,
                key: key,
                expectedGeneration: expectedGeneration,
                allowPrivateNetwork: true,
                allowLoopbackHTTP: true
            ) { return }
        }
        if !Task.isCancelled && RemoteImageCache.shared.currentGeneration() == expectedGeneration {
            self.failed = true
        }
    }

    private func fetchAndCache(
        url: URL,
        key: String,
        expectedGeneration: UInt64,
        allowPrivateNetwork: Bool,
        allowLoopbackHTTP: Bool
    ) async -> Bool {
        guard let decoded = await BoundedImageDownloader.fetchAndDecodeImage(
            url: url,
            allowPrivateNetwork: allowPrivateNetwork,
            allowLoopbackHTTP: allowLoopbackHTTP
        ),
              !Task.isCancelled,
              RemoteImageCache.shared.currentGeneration() == expectedGeneration else {
            return false
        }
        guard RemoteImageCache.shared.store(decoded, for: key, expectedGeneration: expectedGeneration) else {
            return false
        }
        self.image = decoded
        return true
    }
}
