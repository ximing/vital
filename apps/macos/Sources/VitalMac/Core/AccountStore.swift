import CryptoKit
import Foundation

/// Per-account isolated local persistence for task drafts, report drafts, sync cursor, and shown notifications.
final class AccountStore {
    private let baseDirectory: URL
    private let fileManager = FileManager.default
    private let encoder: JSONEncoder
    private let decoder: JSONDecoder

    init(baseDirectory: URL? = nil) {
        if let baseDirectory {
            self.baseDirectory = baseDirectory
        } else {
            let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
                ?? FileManager.default.temporaryDirectory
            self.baseDirectory = appSupport.appendingPathComponent(VitalProtocol.bundleIdentifier, isDirectory: true)
        }
        let enc = JSONEncoder()
        enc.dateEncodingStrategy = .iso8601
        self.encoder = enc
        let dec = JSONDecoder()
        dec.dateDecodingStrategy = .iso8601
        self.decoder = dec
    }

    func accountDirectory(origin: String, userId: String) -> URL {
        let key = "\(origin.lowercased())|\(userId)"
        let digest = SHA256.hash(data: Data(key.utf8)).prefix(12).map { String(format: "%02x", $0) }.joined()
        let dir = baseDirectory.appendingPathComponent("accounts/\(digest)", isDirectory: true)
        try? fileManager.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func atomicWrite<T: Encodable>(_ value: T, to url: URL) {
        do {
            try fileManager.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            let data = try encoder.encode(value)
            try data.write(to: url, options: [.atomic])
        } catch {
            // Non-fatal local cache write failure
        }
    }

    private func read<T: Decodable>(_ type: T.Type, from url: URL) -> T? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        return try? decoder.decode(type, from: data)
    }

    // MARK: - Task Drafts

    private func taskDraftsURL(origin: String, userId: String) -> URL {
        accountDirectory(origin: origin, userId: userId).appendingPathComponent("task-drafts.json")
    }

    func loadTaskDrafts(origin: String, userId: String) -> [String: TaskDraft] {
        read([String: TaskDraft].self, from: taskDraftsURL(origin: origin, userId: userId)) ?? [:]
    }

    func saveTaskDraft(_ draft: TaskDraft, origin: String, userId: String) {
        var all = loadTaskDrafts(origin: origin, userId: userId)
        all[draft.taskId] = draft
        atomicWrite(all, to: taskDraftsURL(origin: origin, userId: userId))
    }

    func removeTaskDraft(taskId: String, origin: String, userId: String) {
        var all = loadTaskDrafts(origin: origin, userId: userId)
        guard all.removeValue(forKey: taskId) != nil else { return }
        atomicWrite(all, to: taskDraftsURL(origin: origin, userId: userId))
    }

    // MARK: - Report Drafts

    private func reportDraftsURL(origin: String, userId: String) -> URL {
        accountDirectory(origin: origin, userId: userId).appendingPathComponent("report-drafts.json")
    }

    func loadReportDrafts(origin: String, userId: String) -> [String: ReportDraft] {
        read([String: ReportDraft].self, from: reportDraftsURL(origin: origin, userId: userId)) ?? [:]
    }

    func saveReportDraft(_ draft: ReportDraft, origin: String, userId: String) {
        var all = loadReportDrafts(origin: origin, userId: userId)
        all[draft.reportId] = draft
        atomicWrite(all, to: reportDraftsURL(origin: origin, userId: userId))
    }

    func removeReportDraft(reportId: String, origin: String, userId: String) {
        var all = loadReportDrafts(origin: origin, userId: userId)
        guard all.removeValue(forKey: reportId) != nil else { return }
        atomicWrite(all, to: reportDraftsURL(origin: origin, userId: userId))
    }

    // MARK: - Sync Cursor

    private func syncCursorURL(origin: String, userId: String) -> URL {
        accountDirectory(origin: origin, userId: userId).appendingPathComponent("sync-cursor.json")
    }

    func loadSyncCursor(origin: String, userId: String) -> String? {
        read(String.self, from: syncCursorURL(origin: origin, userId: userId))
    }

    func saveSyncCursor(_ cursor: String, origin: String, userId: String) {
        atomicWrite(cursor, to: syncCursorURL(origin: origin, userId: userId))
    }

    // MARK: - Shown Notification Keys (Deduplication)

    private func shownNotifsURL(origin: String, userId: String) -> URL {
        accountDirectory(origin: origin, userId: userId).appendingPathComponent("shown-notifs.json")
    }

    func loadShownNotificationKeys(origin: String, userId: String) -> [String] {
        read([String].self, from: shownNotifsURL(origin: origin, userId: userId)) ?? []
    }

    func saveShownNotificationKeys(_ keys: [String], origin: String, userId: String) {
        let trimmed = Array(keys.suffix(250))
        atomicWrite(trimmed, to: shownNotifsURL(origin: origin, userId: userId))
    }
}
