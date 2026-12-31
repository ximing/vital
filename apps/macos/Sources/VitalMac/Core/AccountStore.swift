import CryptoKit
import Foundation

/// Per-account isolated local persistence with in-memory caching and debounced background disk writes
/// so typing in long notes/reports never blocks the main thread.
final class AccountStore {
    private let baseDirectory: URL
    private let fileManager = FileManager.default
    private let ioQueue = DispatchQueue(label: "plus.aimo.vital.mac.account-store", qos: .utility)
    private let lock = NSLock()

    private var taskDraftCache: [String: [String: TaskDraft]] = [:]
    private var reportDraftCache: [String: [String: ReportDraft]] = [:]
    private var pendingWrites: [String: DispatchWorkItem] = [:]

    private static func makeEncoder() -> JSONEncoder {
        let enc = JSONEncoder()
        enc.dateEncodingStrategy = .iso8601
        return enc
    }

    private static func makeDecoder() -> JSONDecoder {
        let dec = JSONDecoder()
        dec.dateDecodingStrategy = .iso8601
        return dec
    }

    init(baseDirectory: URL? = nil) {
        if let baseDirectory {
            self.baseDirectory = baseDirectory
        } else {
            let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
                ?? FileManager.default.temporaryDirectory
            self.baseDirectory = appSupport.appendingPathComponent(VitalProtocol.bundleIdentifier, isDirectory: true)
        }
    }

    private func accountKey(origin: String, userId: String) -> String {
        "\(origin.lowercased())|\(userId)"
    }

    func accountDirectory(origin: String, userId: String) -> URL {
        let key = accountKey(origin: origin, userId: userId)
        let digest = SHA256.hash(data: Data(key.utf8)).prefix(12).map { String(format: "%02x", $0) }.joined()
        let dir = baseDirectory.appendingPathComponent("accounts/\(digest)", isDirectory: true)
        try? fileManager.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func writeAtomicallySync<T: Encodable>(_ value: T, to url: URL) {
        do {
            try fileManager.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            let data = try Self.makeEncoder().encode(value)
            try data.write(to: url, options: [.atomic])
        } catch {
            // Non-fatal local persistence failure
        }
    }

    private func scheduleDebouncedWrite<T: Encodable>(
        key: String,
        delay: TimeInterval,
        to url: URL,
        snapshot: @escaping () -> T
    ) {
        lock.lock()
        pendingWrites[key]?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            let value = snapshot()
            self.writeAtomicallySync(value, to: url)
            self.lock.lock()
            self.pendingWrites.removeValue(forKey: key)
            self.lock.unlock()
        }
        pendingWrites[key] = work
        lock.unlock()

        if delay <= 0 {
            ioQueue.async(execute: work)
        } else {
            ioQueue.asyncAfter(deadline: .now() + delay, execute: work)
        }
    }

    /// Synchronously flushes all pending debounced disk writes (call on quit / sign-out / tests).
    func flushAllSync() {
        lock.lock()
        let items = Array(pendingWrites.values)
        pendingWrites.removeAll()
        lock.unlock()
        for item in items {
            item.cancel()
        }
        ioQueue.sync {
            self.lock.lock()
            let tCache = self.taskDraftCache
            let rCache = self.reportDraftCache
            self.lock.unlock()

            for (key, drafts) in tCache {
                let parts = key.split(separator: "|", maxSplits: 1).map(String.init)
                if parts.count == 2 {
                    self.writeAtomicallySync(drafts, to: self.taskDraftsURL(origin: parts[0], userId: parts[1]))
                }
            }
            for (key, drafts) in rCache {
                let parts = key.split(separator: "|", maxSplits: 1).map(String.init)
                if parts.count == 2 {
                    self.writeAtomicallySync(drafts, to: self.reportDraftsURL(origin: parts[0], userId: parts[1]))
                }
            }
        }
    }

    private func read<T: Decodable>(_ type: T.Type, from url: URL) -> T? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        return try? Self.makeDecoder().decode(type, from: data)
    }

    // MARK: - Task Drafts (in-memory cached + 500ms debounced async disk write)

    private func taskDraftsURL(origin: String, userId: String) -> URL {
        accountDirectory(origin: origin, userId: userId).appendingPathComponent("task-drafts.json")
    }

    func loadTaskDrafts(origin: String, userId: String) -> [String: TaskDraft] {
        let key = accountKey(origin: origin, userId: userId)
        lock.lock()
        if let cached = taskDraftCache[key] {
            lock.unlock()
            return cached
        }
        lock.unlock()
        let loaded = read([String: TaskDraft].self, from: taskDraftsURL(origin: origin, userId: userId)) ?? [:]
        lock.lock()
        taskDraftCache[key] = loaded
        lock.unlock()
        return loaded
    }

    func saveTaskDraft(_ draft: TaskDraft, origin: String, userId: String, immediate: Bool = false) {
        let key = accountKey(origin: origin, userId: userId)
        let url = taskDraftsURL(origin: origin, userId: userId)
        lock.lock()
        var all = taskDraftCache[key] ?? (read([String: TaskDraft].self, from: url) ?? [:])
        all[draft.taskId] = draft
        taskDraftCache[key] = all
        lock.unlock()

        if immediate {
            writeAtomicallySync(all, to: url)
        } else {
            scheduleDebouncedWrite(key: "task|\(key)", delay: 0.5, to: url) { [weak self] in
                guard let self else { return [String: TaskDraft]() }
                self.lock.lock()
                defer { self.lock.unlock() }
                return self.taskDraftCache[key] ?? [:]
            }
        }
    }

    func removeTaskDraft(taskId: String, origin: String, userId: String) {
        let key = accountKey(origin: origin, userId: userId)
        let url = taskDraftsURL(origin: origin, userId: userId)
        lock.lock()
        var all = taskDraftCache[key] ?? (read([String: TaskDraft].self, from: url) ?? [:])
        let removed = all.removeValue(forKey: taskId) != nil
        taskDraftCache[key] = all
        lock.unlock()
        guard removed else { return }
        scheduleDebouncedWrite(key: "task|\(key)", delay: 0, to: url) { [weak self] in
            guard let self else { return [String: TaskDraft]() }
            self.lock.lock()
            defer { self.lock.unlock() }
            return self.taskDraftCache[key] ?? [:]
        }
    }

    // MARK: - Report Drafts (in-memory cached + 500ms debounced async disk write)

    private func reportDraftsURL(origin: String, userId: String) -> URL {
        accountDirectory(origin: origin, userId: userId).appendingPathComponent("report-drafts.json")
    }

    func loadReportDrafts(origin: String, userId: String) -> [String: ReportDraft] {
        let key = accountKey(origin: origin, userId: userId)
        lock.lock()
        if let cached = reportDraftCache[key] {
            lock.unlock()
            return cached
        }
        lock.unlock()
        let loaded = read([String: ReportDraft].self, from: reportDraftsURL(origin: origin, userId: userId)) ?? [:]
        lock.lock()
        reportDraftCache[key] = loaded
        lock.unlock()
        return loaded
    }

    func saveReportDraft(_ draft: ReportDraft, origin: String, userId: String, immediate: Bool = false) {
        let key = accountKey(origin: origin, userId: userId)
        let url = reportDraftsURL(origin: origin, userId: userId)
        lock.lock()
        var all = reportDraftCache[key] ?? (read([String: ReportDraft].self, from: url) ?? [:])
        all[draft.reportId] = draft
        reportDraftCache[key] = all
        lock.unlock()

        if immediate {
            writeAtomicallySync(all, to: url)
        } else {
            scheduleDebouncedWrite(key: "report|\(key)", delay: 0.5, to: url) { [weak self] in
                guard let self else { return [String: ReportDraft]() }
                self.lock.lock()
                defer { self.lock.unlock() }
                return self.reportDraftCache[key] ?? [:]
            }
        }
    }

    func removeReportDraft(reportId: String, origin: String, userId: String) {
        let key = accountKey(origin: origin, userId: userId)
        let url = reportDraftsURL(origin: origin, userId: userId)
        lock.lock()
        var all = reportDraftCache[key] ?? (read([String: ReportDraft].self, from: url) ?? [:])
        let removed = all.removeValue(forKey: reportId) != nil
        reportDraftCache[key] = all
        lock.unlock()
        guard removed else { return }
        scheduleDebouncedWrite(key: "report|\(key)", delay: 0, to: url) { [weak self] in
            guard let self else { return [String: ReportDraft]() }
            self.lock.lock()
            defer { self.lock.unlock() }
            return self.reportDraftCache[key] ?? [:]
        }
    }

    // MARK: - Sync Cursor

    private func syncCursorURL(origin: String, userId: String) -> URL {
        accountDirectory(origin: origin, userId: userId).appendingPathComponent("sync-cursor.json")
    }

    func loadSyncCursor(origin: String, userId: String) -> String? {
        read(String.self, from: syncCursorURL(origin: origin, userId: userId))
    }

    func saveSyncCursor(_ cursor: String, origin: String, userId: String) {
        let url = syncCursorURL(origin: origin, userId: userId)
        ioQueue.async { [weak self] in
            self?.writeAtomicallySync(cursor, to: url)
        }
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
        let url = shownNotifsURL(origin: origin, userId: userId)
        ioQueue.async { [weak self] in
            self?.writeAtomicallySync(trimmed, to: url)
        }
    }

    // MARK: - Offline Write Queue

    private func offlineQueueURL(origin: String, userId: String) -> URL {
        accountDirectory(origin: origin, userId: userId).appendingPathComponent("offline-queue.json")
    }

    func loadOfflineQueue(origin: String, userId: String) -> [OfflineOperation] {
        read([OfflineOperation].self, from: offlineQueueURL(origin: origin, userId: userId)) ?? []
    }

    func saveOfflineQueue(_ queue: [OfflineOperation], origin: String, userId: String) {
        let url = offlineQueueURL(origin: origin, userId: userId)
        writeAtomicallySync(queue, to: url)
    }

    // MARK: - Selected macOS EventKit Calendars

    private func selectedCalendarsURL(origin: String, userId: String) -> URL {
        accountDirectory(origin: origin, userId: userId).appendingPathComponent("selected-calendars.json")
    }

    /// Returns `nil` when the user has not explicitly restricted calendars (sync all non-subscribed).
    func loadSelectedCalendarIds(origin: String, userId: String) -> Set<String>? {
        guard let list = read([String].self, from: selectedCalendarsURL(origin: origin, userId: userId)) else {
            return nil
        }
        return Set(list)
    }

    func saveSelectedCalendarIds(_ ids: Set<String>?, origin: String, userId: String) {
        let url = selectedCalendarsURL(origin: origin, userId: userId)
        if let ids {
            writeAtomicallySync(Array(ids).sorted(), to: url)
        } else {
            try? fileManager.removeItem(at: url)
        }
    }
}
