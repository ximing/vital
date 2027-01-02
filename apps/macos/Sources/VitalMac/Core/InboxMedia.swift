import Foundation

/// Clipboard data has to be kept in memory. Files are opened one at a time
/// when the user submits the sheet, with a second check before reading.
struct InboxMedia: Sendable {
    static let maxFileBytes = 25 * 1024 * 1024
    static let maxItems = 200 // MAX_INBOX_ASSETS in @vital/dto
    private static let maxBufferedBytes = 100 * 1024 * 1024

    static let supportedInboxAssetMimes: Set<String> = [
        "image/jpeg", "image/png", "image/webp", "image/gif", "image/heic", "image/heif",
        "video/mp4", "video/webm", "video/quicktime",
    ]

    static let supportedEditorAttachmentMimes: Set<String> = [
        "image/jpeg", "image/png", "image/webp", "image/gif", "image/heic", "image/heif",
        "application/pdf", "text/plain", "text/markdown",
        "video/mp4", "video/webm", "video/quicktime", "video/x-matroska",
        "audio/mpeg", "audio/mp4", "audio/aac", "audio/ogg", "audio/wav", "audio/flac",
    ]

    static let supportedInboxFileMimes: Set<String> = supportedInboxAssetMimes.union([
        "text/markdown", "text/plain",
    ])

    static func mimeType(for url: URL) -> String? {
        switch url.pathExtension.lowercased() {
        case "png": return "image/png"
        case "jpg", "jpeg": return "image/jpeg"
        case "webp": return "image/webp"
        case "gif": return "image/gif"
        case "heic": return "image/heic"
        case "heif": return "image/heif"
        case "mp4": return "video/mp4"
        case "webm": return "video/webm"
        case "mov": return "video/quicktime"
        case "mkv": return "video/x-matroska"
        case "pdf": return "application/pdf"
        case "md", "markdown": return "text/markdown"
        case "txt": return "text/plain"
        case "mp3": return "audio/mpeg"
        case "m4a": return "audio/mp4"
        case "aac": return "audio/aac"
        case "ogg": return "audio/ogg"
        case "wav": return "audio/wav"
        case "flac": return "audio/flac"
        default: return nil
        }
    }

    /// Resolves symlinks and validates that a local file is a regular file within `maxBytes`
    /// and has an allowed MIME type (when `allowedMimes` is provided).
    static func validatedLocalFile(
        _ url: URL,
        allowedMimes: Set<String>? = nil,
        maxBytes: Int = InboxMedia.maxFileBytes
    ) -> InboxMedia? {
        guard url.isFileURL else { return nil }
        let resolved = url.resolvingSymlinksInPath()
        guard let values = try? resolved.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey, .contentModificationDateKey]),
              values.isRegularFile == true,
              let size = values.fileSize, size > 0, size <= maxBytes,
              let mime = mimeType(for: resolved) else {
            return nil
        }
        if let allowedMimes, !allowedMimes.contains(mime) {
            return nil
        }
        return InboxMedia(fileURL: resolved, mime: mime, byteCount: size, modified: values.contentModificationDate)
    }

    private enum Source: Sendable {
        case memory(Data)
        case file(URL, modified: Date?)
    }

    private let source: Source
    let mime: String
    let filename: String
    let byteCount: Int

    init(data: Data, mime: String, filename: String) {
        source = .memory(data)
        self.mime = mime
        self.filename = filename
        byteCount = data.count
    }

    init(fileURL: URL, mime: String, byteCount: Int, modified: Date?) {
        source = .file(fileURL.resolvingSymlinksInPath(), modified: modified)
        self.mime = mime
        self.filename = fileURL.lastPathComponent
        self.byteCount = byteCount
    }

    private var bufferedBytes: Int {
        if case .memory = source { return byteCount }
        return 0
    }

    static func canAppend(_ media: InboxMedia, to batch: [InboxMedia]) -> Bool {
        batch.count < maxItems && (1...maxFileBytes).contains(media.byteCount)
            && batch.reduce(media.bufferedBytes) { $0 + $1.bufferedBytes } <= maxBufferedBytes
    }

    private struct ChangedFile: LocalizedError {
        let filename: String
        var errorDescription: String? { "文件「\(filename)」已更改或无法读取，请重新选择。" }
    }

    func loadData() async throws -> Data {
        guard (1...Self.maxFileBytes).contains(byteCount) else { throw ChangedFile(filename: filename) }
        switch source {
        case .memory(let data):
            return data
        case .file(let original, let modified):
            let url = URL(fileURLWithPath: original.path)
            guard url.resolvingSymlinksInPath() == url,
                  let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey, .contentModificationDateKey]),
                  values.isRegularFile == true, values.fileSize == byteCount,
                  values.contentModificationDate == modified,
                  let file = try? FileHandle(forReadingFrom: url) else { throw ChangedFile(filename: filename) }
            defer { try? file.close() }
            guard let data = try file.read(upToCount: byteCount + 1), data.count == byteCount else {
                throw ChangedFile(filename: filename)
            }
            return data
        }
    }
}

/// The API replaces the whole list. Build a single ordered, duplicate-free
/// snapshot for new captures, incremental attachments and removals.
struct InboxAssetPatch: Encodable, Sendable {
    struct Reference: Encodable, Sendable {
        let attachmentId: String
        let originalSrc: String
        let sortOrder: Int
    }

    let assets: [Reference]

    init(existing: [InboxAsset], adding new: [(id: String, filename: String)] = []) {
        var seen = Set<String>()
        var ordered = [Reference]()
        for (id, name) in existing.map({ ($0.attachmentId, $0.originalSrc) }) + new where seen.insert(id).inserted {
            ordered.append(Reference(attachmentId: id, originalSrc: name, sortOrder: ordered.count))
        }
        assets = ordered
    }
}
