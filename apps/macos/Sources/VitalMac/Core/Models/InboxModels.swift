import Foundation

// MARK: - Inbox

enum InboxFilterStatus: String, CaseIterable, Identifiable, Sendable {
    case all
    case unread
    case later
    case archived
    case converted

    var id: String { rawValue }

    var label: String {
        switch self {
        case .all: return "全部"
        case .unread: return "未读"
        case .later: return "稍后读"
        case .archived: return "已归档"
        case .converted: return "已转待办"
        }
    }

    var queryValue: String? {
        self == .all ? nil : rawValue
    }
}

struct InboxAsset: Codable, Equatable, Identifiable, Sendable {
    let id: String
    let attachmentId: String
    let mime: String
    let url: String?
    let originalSrc: String
    let sortOrder: Int
}

struct InboxItem: Codable, Equatable, Identifiable, Sendable {
    let id: String
    var title: String
    var outcomeId: String?
    var originalUrl: String?
    var canonicalUrl: String?
    var extractedText: String?
    var excerpt: String?
    var byline: String?
    var siteName: String?
    var status: String
    var source: String
    var capturedAt: String
    var readAt: String?
    var convertedTaskId: String?
    var tagIds: [String]
    var assets: [InboxAsset]?
    var deletedAt: String?
    var createdAt: String
    var updatedAt: String

    /// Never retain a full article in the sidebar after visiting a row.
    var listSummary: InboxItem {
        var summary = self
        summary.extractedText = nil
        return summary
    }
}

struct InboxCollection: Codable, Equatable, Sendable {
    let items: [InboxItem]
    let nextCursor: String?
}

struct InboxMarkdownResponse: Codable, Equatable, Sendable {
    let markdown: String
}

struct InboxExtractPreview: Codable, Equatable, Sendable {
    let title: String
    let originalUrl: String?
    let extractedText: String?
    let excerpt: String?
    let byline: String?
    let siteName: String?
}

struct ConvertInboxResponse: Codable, Equatable, Sendable {
    let inbox: InboxItem
    let task: VitalTask
}

struct InboxDraft: Codable, Equatable, Sendable {
    let itemId: String
    var title: String
    var body: String
    let baseTitle: String
    let baseBody: String
    var updatedAt: Date
}

// MARK: - Uploads

struct UploadedPartInfo: Codable, Equatable, Sendable {
    let partNumber: Int
    let size: Int
    let etag: String
}

struct UploadInitResponse: Codable, Equatable, Sendable {
    let id: String
    let uploadId: String
    let partSize: Int
    let totalParts: Int
    let parts: [UploadedPartInfo]
}

struct PartPresignResponse: Codable, Equatable, Sendable {
    let url: String
    let expiresIn: Int
}

struct UploadCompleteResponse: Codable, Equatable, Sendable {
    let id: String
    let status: String
    let mime: String
    let size: Int
    let ownerType: String
}

struct UploadUrlResponse: Codable, Equatable, Sendable {
    let url: String
    let expiresIn: Int
}
