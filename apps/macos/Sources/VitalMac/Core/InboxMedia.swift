import Foundation

/// Clipboard data has to be kept in memory. Files are opened one at a time
/// when the user submits the sheet, with a second check before reading.
struct InboxMedia: Sendable {
    static let maxFileBytes = 25 * 1024 * 1024
    static let maxItems = 200 // MAX_INBOX_ASSETS in @vital/dto
    private static let maxBufferedBytes = 100 * 1024 * 1024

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
