import CryptoKit
import Foundation

struct InboxDraft: Codable, Equatable, Sendable {
    let itemId: String
    var title: String
    var body: String
    let baseTitle: String
    let baseBody: String
    var updatedAt: Date
}

/// A bad record must not hide the other records in a valid JSON collection.
private struct Recoverable<Record: Decodable>: Decodable {
    let value: Record?
    init(from decoder: Decoder) { value = try? Record(from: decoder) }
}

/// Caches, callbacks and pending writes are protected by lock. Reads of user-authored
/// files, backups and all disk writes run on ioQueue. Never wait on ioQueue while locked.
final class AccountStore: @unchecked Sendable {
    private let baseDirectory: URL
    private let fileManager = FileManager.default
    private let ioQueue = DispatchQueue(label: "plus.aimo.vital.mac.account-store", qos: .utility)
    private let lock = NSLock()

    private final class DraftCache<Record: Codable> {
        let fileName: String
        var values: [URL: [String: Record]] = [:]
        init(_ fileName: String) { self.fileName = fileName }
    }

    private struct PendingWrite {
        let id: UUID
        let timer: DispatchWorkItem
        let save: () -> Bool
    }

    enum StorageIssue: Sendable {
        case unreadable, incompatible, writeFailed
    }

    typealias IssueHandler = @MainActor @Sendable (URL, StorageIssue) -> Void
    private var issueHandler: IssueHandler?
    private var needsBackup = Set<URL>() // ioQueue only
    private var pendingWrites: [URL: PendingWrite] = [:]
    private var directoryCache: [String: URL] = [:]
    private let taskDrafts = DraftCache<TaskDraft>("task-drafts.json")
    private let reportDrafts = DraftCache<ReportDraft>("report-drafts.json")
    private let inboxDrafts = DraftCache<InboxDraft>("inbox-drafts.json")
    private var syncCursorCache: [String: String] = [:]
    private var shownNotifsCache: [String: [String]] = [:]
    private var offlineQueueCache: [String: [OfflineOperation]] = [:]
    private var cachedListsCache: [String: [VitalList]] = [:]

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
        lock.lock()
        if let cached = directoryCache[key] {
            lock.unlock()
            return cached
        }
        lock.unlock()

        let digest = SHA256.hash(data: Data(key.utf8)).prefix(12).map { String(format: "%02x", $0) }.joined()
        let dir = baseDirectory.appendingPathComponent("accounts/\(digest)", isDirectory: true)

        lock.lock()
        directoryCache[key] = dir
        lock.unlock()
        return dir
    }

    func setIssueHandler(_ handler: @escaping IssueHandler) {
        lock.withLock { issueHandler = handler }
    }

    private func report(_ issue: StorageIssue, at url: URL) {
        guard let handler = lock.withLock({ issueHandler }) else { return }
        Task { @MainActor in handler(url, issue) }
    }

    /// Missing on first launch is normal. A read or decode failure instead protects
    /// the original until the user actually makes a change and a backup succeeds.
    private func readUserData<T: Decodable>(
        _ type: T.Type, from url: URL, recover: (Data) -> T?
    ) -> T? {
        let data: Data
        do {
            data = try Data(contentsOf: url)
        } catch CocoaError.fileReadNoSuchFile {
            return nil
        } catch {
            needsBackup.insert(url)
            report(.unreadable, at: url)
            return nil
        }
        do {
            return try Self.makeDecoder().decode(type, from: data)
        } catch {
            needsBackup.insert(url)
            report(.incompatible, at: url)
            return recover(data)
        }
    }

    @discardableResult
    private func writeAtomicallyOnIOQueue<T: Encodable>(_ value: T, to url: URL) -> Bool {
        do {
            try fileManager.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            let data = try Self.makeEncoder().encode(value)
            if needsBackup.contains(url) {
                // Preserve even a completely unreadable file. Never replace it if copying fails.
                do {
                    let original = try Data(contentsOf: url)
                    try original.write(to: url.appendingPathExtension("recovery-\(UUID().uuidString)"), options: .withoutOverwriting)
                } catch CocoaError.fileReadNoSuchFile {
                    // A previously unavailable directory is now writable and no file exists.
                }
                needsBackup.remove(url)
            }
            try data.write(to: url, options: [.atomic])
            return true
        } catch {
            report(.writeFailed, at: url)
            return false
        }
    }

    private func read<T: Decodable>(_ type: T.Type, from url: URL) -> T? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        return try? Self.makeDecoder().decode(type, from: data)
    }

    // MARK: - Drafts

    private func loadDrafts<T>(_ cache: DraftCache<T>, from url: URL) -> [String: T] {
        if let cached = lock.withLock({ cache.values[url] }) { return cached }
        return ioQueue.sync {
            if let cached = lock.withLock({ cache.values[url] }) { return cached }
            let loaded = readUserData([String: T].self, from: url) { data in
                try? Self.makeDecoder().decode([String: Recoverable<T>].self, from: data).compactMapValues(\.value)
            } ?? [:]
            lock.withLock { cache.values[url] = loaded }
            return loaded
        }
    }

    private func updateDraft<T>(
        _ cache: DraftCache<T>, id: String, value: T?, origin: String, userId: String, immediate: Bool
    ) {
        let url = accountDirectory(origin: origin, userId: userId).appendingPathComponent(cache.fileName)
        _ = loadDrafts(cache, from: url)
        let revision = UUID()
        let timer = DispatchWorkItem { [weak self] in
            self?.writePending(url, revision: revision)
        }
        lock.lock()
        if value == nil && cache.values[url]?[id] == nil {
            lock.unlock()
            return
        }
        cache.values[url]?[id] = value
        pendingWrites[url]?.timer.cancel()
        pendingWrites[url] = PendingWrite(id: revision, timer: timer) { [weak self] in
            guard let self, let snapshot = self.lock.withLock({ cache.values[url] }) else { return false }
            return self.writeAtomicallyOnIOQueue(snapshot, to: url)
        }
        lock.unlock()
        if immediate {
            ioQueue.async(execute: timer)
        } else {
            ioQueue.asyncAfter(deadline: .now() + 0.5, execute: timer)
        }
    }

    /// ioQueue only. Failed writes remain dirty for the next edit or explicit flush.
    @discardableResult
    private func writePending(_ url: URL, revision: UUID) -> Bool {
        guard let pending = lock.withLock({ pendingWrites[url] }), pending.id == revision else { return true }
        guard pending.save() else { return false }
        lock.withLock {
            if pendingWrites[url]?.id == revision { pendingWrites[url] = nil }
        }
        return true
    }

    /// Drain earlier writes and only flush modified drafts, never every loaded account.
    @discardableResult
    func flushAllSync() -> Bool {
        ioQueue.sync {
            let pending = lock.withLock { pendingWrites }
            var success = true
            for (url, write) in pending {
                write.timer.cancel()
                if !writePending(url, revision: write.id) { success = false }
            }
            return success
        }
    }

    func loadTaskDrafts(origin: String, userId: String) -> [String: TaskDraft] {
        loadDrafts(taskDrafts, from: accountDirectory(origin: origin, userId: userId).appendingPathComponent(taskDrafts.fileName))
    }

    func saveTaskDraft(_ draft: TaskDraft, origin: String, userId: String, immediate: Bool = false) {
        updateDraft(taskDrafts, id: draft.taskId, value: draft, origin: origin, userId: userId, immediate: immediate)
    }

    func removeTaskDraft(taskId: String, origin: String, userId: String) {
        updateDraft(taskDrafts, id: taskId, value: nil, origin: origin, userId: userId, immediate: true)
    }

    func loadReportDrafts(origin: String, userId: String) -> [String: ReportDraft] {
        loadDrafts(reportDrafts, from: accountDirectory(origin: origin, userId: userId).appendingPathComponent(reportDrafts.fileName))
    }

    func saveReportDraft(_ draft: ReportDraft, origin: String, userId: String, immediate: Bool = false) {
        updateDraft(reportDrafts, id: draft.reportId, value: draft, origin: origin, userId: userId, immediate: immediate)
    }

    func removeReportDraft(reportId: String, origin: String, userId: String) {
        updateDraft(reportDrafts, id: reportId, value: nil, origin: origin, userId: userId, immediate: true)
    }

    func loadInboxDrafts(origin: String, userId: String) -> [String: InboxDraft] {
        loadDrafts(inboxDrafts, from: accountDirectory(origin: origin, userId: userId).appendingPathComponent(inboxDrafts.fileName))
    }

    func saveInboxDraft(_ draft: InboxDraft, origin: String, userId: String, immediate: Bool = false) {
        updateDraft(inboxDrafts, id: draft.itemId, value: draft, origin: origin, userId: userId, immediate: immediate)
    }

    func removeInboxDraft(itemId: String, origin: String, userId: String) {
        updateDraft(inboxDrafts, id: itemId, value: nil, origin: origin, userId: userId, immediate: true)
    }

    // MARK: - Sync Cursor (cached under lock so reads never see stale pre-ioQueue files)

    private func syncCursorURL(origin: String, userId: String) -> URL {
        accountDirectory(origin: origin, userId: userId).appendingPathComponent("sync-cursor.json")
    }

    func loadSyncCursor(origin: String, userId: String) -> String? {
        let key = accountKey(origin: origin, userId: userId)
        lock.lock()
        if let cached = syncCursorCache[key] {
            lock.unlock()
            return cached
        }
        lock.unlock()
        guard let loaded = read(String.self, from: syncCursorURL(origin: origin, userId: userId)) else { return nil }
        lock.lock()
        if syncCursorCache[key] == nil { syncCursorCache[key] = loaded }
        let res = syncCursorCache[key] ?? loaded
        lock.unlock()
        return res
    }

    func saveSyncCursor(_ cursor: String, origin: String, userId: String) {
        let key = accountKey(origin: origin, userId: userId)
        lock.lock()
        syncCursorCache[key] = cursor
        lock.unlock()
        let url = syncCursorURL(origin: origin, userId: userId)
        ioQueue.async { [weak self] in
            self?.writeAtomicallyOnIOQueue(cursor, to: url)
        }
    }

    // MARK: - Shown Notification Keys (Deduplication)

    private func shownNotifsURL(origin: String, userId: String) -> URL {
        accountDirectory(origin: origin, userId: userId).appendingPathComponent("shown-notifs.json")
    }

    func loadShownNotificationKeys(origin: String, userId: String) -> [String] {
        let key = accountKey(origin: origin, userId: userId)
        lock.lock()
        if let cached = shownNotifsCache[key] {
            lock.unlock()
            return cached
        }
        lock.unlock()
        let loaded = read([String].self, from: shownNotifsURL(origin: origin, userId: userId)) ?? []
        lock.lock()
        if shownNotifsCache[key] == nil { shownNotifsCache[key] = loaded }
        let res = shownNotifsCache[key] ?? loaded
        lock.unlock()
        return res
    }

    func saveShownNotificationKeys(_ keys: [String], origin: String, userId: String) {
        let key = accountKey(origin: origin, userId: userId)
        let trimmed = Array(keys.suffix(250))
        lock.lock()
        shownNotifsCache[key] = trimmed
        lock.unlock()
        let url = shownNotifsURL(origin: origin, userId: userId)
        ioQueue.async { [weak self] in
            self?.writeAtomicallyOnIOQueue(trimmed, to: url)
        }
    }

    // MARK: - Offline Write Queue

    private func offlineQueueURL(origin: String, userId: String) -> URL {
        accountDirectory(origin: origin, userId: userId).appendingPathComponent("offline-queue.json")
    }

    func loadOfflineQueue(origin: String, userId: String) -> [OfflineOperation] {
        let key = accountKey(origin: origin, userId: userId)
        if let cached = lock.withLock({ offlineQueueCache[key] }) { return cached }
        let url = offlineQueueURL(origin: origin, userId: userId)
        return ioQueue.sync {
            if let cached = lock.withLock({ offlineQueueCache[key] }) { return cached }
            let loaded = readUserData([OfflineOperation].self, from: url) { data in
                try? Self.makeDecoder().decode([Recoverable<OfflineOperation>].self, from: data).compactMap(\.value)
            } ?? []
            lock.withLock { offlineQueueCache[key] = loaded }
            return loaded
        }
    }

    /// Confirm the atomic replacement before publishing success or clearing the input.
    @discardableResult
    func saveOfflineQueue(_ queue: [OfflineOperation], origin: String, userId: String) -> Bool {
        let key = accountKey(origin: origin, userId: userId)
        let url = offlineQueueURL(origin: origin, userId: userId)
        _ = loadOfflineQueue(origin: origin, userId: userId)
        return ioQueue.sync {
            guard writeAtomicallyOnIOQueue(queue, to: url) else { return false }
            lock.withLock { offlineQueueCache[key] = queue }
            return true
        }
    }

    // MARK: - Cached Lists (for Offline Cold-Start Task Creation)

    private func cachedListsURL(origin: String, userId: String) -> URL {
        accountDirectory(origin: origin, userId: userId).appendingPathComponent("cached-lists.json")
    }

    func loadCachedLists(origin: String, userId: String) -> [VitalList] {
        let key = accountKey(origin: origin, userId: userId)
        lock.lock()
        if let cached = cachedListsCache[key] {
            lock.unlock()
            return cached
        }
        lock.unlock()
        let loaded = read([VitalList].self, from: cachedListsURL(origin: origin, userId: userId)) ?? []
        lock.lock()
        if cachedListsCache[key] == nil { cachedListsCache[key] = loaded }
        let res = cachedListsCache[key] ?? loaded
        lock.unlock()
        return res
    }

    func saveCachedLists(_ lists: [VitalList], origin: String, userId: String) {
        let key = accountKey(origin: origin, userId: userId)
        lock.lock()
        cachedListsCache[key] = lists
        lock.unlock()
        let url = cachedListsURL(origin: origin, userId: userId)
        ioQueue.async { [weak self] in
            self?.writeAtomicallyOnIOQueue(lists, to: url)
        }
    }

    // MARK: - Selected macOS EventKit Calendars

    private func selectedCalendarsURL(origin: String, userId: String) -> URL {
        accountDirectory(origin: origin, userId: userId).appendingPathComponent("selected-calendars.json")
    }

    enum CalendarSelectionState: Equatable {
        case unrestricted, restricted(Set<String>), unavailable
    }

    func calendarSelection(origin: String, userId: String) -> CalendarSelectionState {
        let url = selectedCalendarsURL(origin: origin, userId: userId)
        return ioQueue.sync {
            if let ids = readUserData([String].self, from: url, recover: { _ in nil }) {
                return .restricted(Set(ids))
            }
            return needsBackup.contains(url) ? .unavailable : .unrestricted
        }
    }

    func loadSelectedCalendarIds(origin: String, userId: String) -> Set<String>? {
        if case .restricted(let ids) = calendarSelection(origin: origin, userId: userId) { return ids }
        return nil
    }

    func saveSelectedCalendarIds(
        _ ids: Set<String>, origin: String, userId: String,
        completion: (@MainActor @Sendable (Bool) -> Void)? = nil
    ) {
        let url = selectedCalendarsURL(origin: origin, userId: userId)
        ioQueue.async {
            let saved = self.writeAtomicallyOnIOQueue(Array(ids).sorted(), to: url)
            if let completion { Task { @MainActor in completion(saved) } }
        }
    }
}
