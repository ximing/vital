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

/// Per-account isolated local persistence with memoized paths, lock-free I/O,
/// in-memory caches, and serialized background writes on `ioQueue`.
final class AccountStore {
    private let baseDirectory: URL
    private let fileManager = FileManager.default
    private let ioQueue = DispatchQueue(label: "plus.aimo.vital.mac.account-store", qos: .utility)
    private let lock = NSLock()

    private enum CachedCalendarSelection {
        case unrestricted
        case restricted(Set<String>)
    }

    private var directoryCache: [String: URL] = [:]
    private var taskDraftCache: [String: [String: TaskDraft]] = [:]
    private var reportDraftCache: [String: [String: ReportDraft]] = [:]
    private var inboxDraftCache: [String: [String: InboxDraft]] = [:]
    private var syncCursorCache: [String: String] = [:]
    private var shownNotifsCache: [String: [String]] = [:]
    private var offlineQueueCache: [String: [OfflineOperation]] = [:]
    private var cachedListsCache: [String: [VitalList]] = [:]
    private var selectedCalendarsCache: [String: CachedCalendarSelection] = [:]
    private var pendingWrites: [String: DispatchWorkItem] = [:]
    private var pendingWriteIds: [String: UUID] = [:]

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

    private func writeAtomicallyOnIOQueue<T: Encodable>(_ value: T, to url: URL) {
        do {
            try fileManager.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            let data = try Self.makeEncoder().encode(value)
            try data.write(to: url, options: [.atomic])
        } catch {
            // Non-fatal local persistence failure
        }
    }

    private func scheduleWrite<T: Encodable>(
        key: String,
        delay: TimeInterval,
        to url: URL,
        snapshot: @escaping () -> T
    ) {
        let writeId = UUID()
        lock.lock()
        pendingWrites[key]?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            let value = snapshot()
            self.writeAtomicallyOnIOQueue(value, to: url)
            self.lock.lock()
            if self.pendingWriteIds[key] == writeId {
                self.pendingWrites.removeValue(forKey: key)
                self.pendingWriteIds.removeValue(forKey: key)
            }
            self.lock.unlock()
        }
        pendingWrites[key] = work
        pendingWriteIds[key] = writeId
        lock.unlock()

        if delay <= 0 {
            ioQueue.async(execute: work)
        } else {
            ioQueue.asyncAfter(deadline: .now() + delay, execute: work)
        }
    }

    /// Synchronously flushes all queued and debounced writes (call on quit / sign-out / tests).
    func flushAllSync() {
        lock.lock()
        let items = Array(pendingWrites.values)
        pendingWrites.removeAll()
        pendingWriteIds.removeAll()
        lock.unlock()
        for item in items {
            item.cancel()
        }
        ioQueue.sync {
            self.lock.lock()
            let tCache = self.taskDraftCache
            let rCache = self.reportDraftCache
            let iCache = self.inboxDraftCache
            self.lock.unlock()

            for (key, drafts) in tCache {
                let parts = key.split(separator: "|", maxSplits: 1).map(String.init)
                if parts.count == 2 {
                    self.writeAtomicallyOnIOQueue(drafts, to: self.taskDraftsURL(origin: parts[0], userId: parts[1]))
                }
            }
            for (key, drafts) in rCache {
                let parts = key.split(separator: "|", maxSplits: 1).map(String.init)
                if parts.count == 2 {
                    self.writeAtomicallyOnIOQueue(drafts, to: self.reportDraftsURL(origin: parts[0], userId: parts[1]))
                }
            }
            for (key, drafts) in iCache {
                let parts = key.split(separator: "|", maxSplits: 1).map(String.init)
                if parts.count == 2 {
                    self.writeAtomicallyOnIOQueue(drafts, to: self.inboxDraftsURL(origin: parts[0], userId: parts[1]))
                }
            }
        }
    }

    private func read<T: Decodable>(_ type: T.Type, from url: URL) -> T? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        return try? Self.makeDecoder().decode(type, from: data)
    }

    // MARK: - Task Drafts (in-memory cached + debounced serialized ioQueue write)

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

        let url = taskDraftsURL(origin: origin, userId: userId)
        let loaded = read([String: TaskDraft].self, from: url) ?? [:]
        lock.lock()
        if taskDraftCache[key] == nil {
            taskDraftCache[key] = loaded
        }
        let result = taskDraftCache[key] ?? loaded
        lock.unlock()
        return result
    }

    func saveTaskDraft(_ draft: TaskDraft, origin: String, userId: String, immediate: Bool = false) {
        let key = accountKey(origin: origin, userId: userId)
        let url = taskDraftsURL(origin: origin, userId: userId)
        var existing = loadTaskDrafts(origin: origin, userId: userId)
        lock.lock()
        existing = taskDraftCache[key] ?? existing
        existing[draft.taskId] = draft
        taskDraftCache[key] = existing
        lock.unlock()

        scheduleWrite(key: "task|\(key)", delay: immediate ? 0 : 0.5, to: url) { [weak self] in
            guard let self else { return [String: TaskDraft]() }
            self.lock.lock()
            defer { self.lock.unlock() }
            return self.taskDraftCache[key] ?? [:]
        }
    }

    func removeTaskDraft(taskId: String, origin: String, userId: String) {
        let key = accountKey(origin: origin, userId: userId)
        let url = taskDraftsURL(origin: origin, userId: userId)
        var existing = loadTaskDrafts(origin: origin, userId: userId)
        lock.lock()
        existing = taskDraftCache[key] ?? existing
        let removed = existing.removeValue(forKey: taskId) != nil
        taskDraftCache[key] = existing
        lock.unlock()
        guard removed else { return }
        scheduleWrite(key: "task|\(key)", delay: 0, to: url) { [weak self] in
            guard let self else { return [String: TaskDraft]() }
            self.lock.lock()
            defer { self.lock.unlock() }
            return self.taskDraftCache[key] ?? [:]
        }
    }

    // MARK: - Report Drafts (in-memory cached + debounced serialized ioQueue write)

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

        let url = reportDraftsURL(origin: origin, userId: userId)
        let loaded = read([String: ReportDraft].self, from: url) ?? [:]
        lock.lock()
        if reportDraftCache[key] == nil {
            reportDraftCache[key] = loaded
        }
        let result = reportDraftCache[key] ?? loaded
        lock.unlock()
        return result
    }

    func saveReportDraft(_ draft: ReportDraft, origin: String, userId: String, immediate: Bool = false) {
        let key = accountKey(origin: origin, userId: userId)
        let url = reportDraftsURL(origin: origin, userId: userId)
        var existing = loadReportDrafts(origin: origin, userId: userId)
        lock.lock()
        existing = reportDraftCache[key] ?? existing
        existing[draft.reportId] = draft
        reportDraftCache[key] = existing
        lock.unlock()

        scheduleWrite(key: "report|\(key)", delay: immediate ? 0 : 0.5, to: url) { [weak self] in
            guard let self else { return [String: ReportDraft]() }
            self.lock.lock()
            defer { self.lock.unlock() }
            return self.reportDraftCache[key] ?? [:]
        }
    }

    func removeReportDraft(reportId: String, origin: String, userId: String) {
        let key = accountKey(origin: origin, userId: userId)
        let url = reportDraftsURL(origin: origin, userId: userId)
        var existing = loadReportDrafts(origin: origin, userId: userId)
        lock.lock()
        existing = reportDraftCache[key] ?? existing
        let removed = existing.removeValue(forKey: reportId) != nil
        reportDraftCache[key] = existing
        lock.unlock()
        guard removed else { return }
        scheduleWrite(key: "report|\(key)", delay: 0, to: url) { [weak self] in
            guard let self else { return [String: ReportDraft]() }
            self.lock.lock()
            defer { self.lock.unlock() }
            return self.reportDraftCache[key] ?? [:]
        }
    }

    // MARK: - Inbox Drafts (in-memory cached + debounced serialized ioQueue write)

    private func inboxDraftsURL(origin: String, userId: String) -> URL {
        accountDirectory(origin: origin, userId: userId).appendingPathComponent("inbox-drafts.json")
    }

    func loadInboxDrafts(origin: String, userId: String) -> [String: InboxDraft] {
        let key = accountKey(origin: origin, userId: userId)
        lock.lock()
        if let cached = inboxDraftCache[key] {
            lock.unlock()
            return cached
        }
        lock.unlock()

        let url = inboxDraftsURL(origin: origin, userId: userId)
        let loaded = read([String: InboxDraft].self, from: url) ?? [:]
        lock.lock()
        if inboxDraftCache[key] == nil {
            inboxDraftCache[key] = loaded
        }
        let result = inboxDraftCache[key] ?? loaded
        lock.unlock()
        return result
    }

    func saveInboxDraft(_ draft: InboxDraft, origin: String, userId: String, immediate: Bool = false) {
        let key = accountKey(origin: origin, userId: userId)
        let url = inboxDraftsURL(origin: origin, userId: userId)
        var existing = loadInboxDrafts(origin: origin, userId: userId)
        lock.lock()
        existing = inboxDraftCache[key] ?? existing
        existing[draft.itemId] = draft
        inboxDraftCache[key] = existing
        lock.unlock()

        scheduleWrite(key: "inbox|\(key)", delay: immediate ? 0 : 0.5, to: url) { [weak self] in
            guard let self else { return [String: InboxDraft]() }
            self.lock.lock()
            defer { self.lock.unlock() }
            return self.inboxDraftCache[key] ?? [:]
        }
    }

    func removeInboxDraft(itemId: String, origin: String, userId: String) {
        let key = accountKey(origin: origin, userId: userId)
        let url = inboxDraftsURL(origin: origin, userId: userId)
        var existing = loadInboxDrafts(origin: origin, userId: userId)
        lock.lock()
        existing = inboxDraftCache[key] ?? existing
        let removed = existing.removeValue(forKey: itemId) != nil
        inboxDraftCache[key] = existing
        lock.unlock()
        guard removed else { return }
        scheduleWrite(key: "inbox|\(key)", delay: 0, to: url) { [weak self] in
            guard let self else { return [String: InboxDraft]() }
            self.lock.lock()
            defer { self.lock.unlock() }
            return self.inboxDraftCache[key] ?? [:]
        }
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
        lock.lock()
        if let cached = offlineQueueCache[key] {
            lock.unlock()
            return cached
        }
        lock.unlock()
        let loaded = read([OfflineOperation].self, from: offlineQueueURL(origin: origin, userId: userId)) ?? []
        lock.lock()
        if offlineQueueCache[key] == nil { offlineQueueCache[key] = loaded }
        let res = offlineQueueCache[key] ?? loaded
        lock.unlock()
        return res
    }

    func saveOfflineQueue(_ queue: [OfflineOperation], origin: String, userId: String) {
        let key = accountKey(origin: origin, userId: userId)
        lock.lock()
        offlineQueueCache[key] = queue
        lock.unlock()
        let url = offlineQueueURL(origin: origin, userId: userId)
        ioQueue.async { [weak self] in
            self?.writeAtomicallyOnIOQueue(queue, to: url)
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

    /// Returns `nil` when the user has not explicitly restricted calendars (sync all non-subscribed).
    func loadSelectedCalendarIds(origin: String, userId: String) -> Set<String>? {
        let key = accountKey(origin: origin, userId: userId)
        lock.lock()
        if let cached = selectedCalendarsCache[key] {
            lock.unlock()
            switch cached {
            case .unrestricted: return nil
            case .restricted(let set): return set
            }
        }
        lock.unlock()
        let loaded: Set<String>? = read([String].self, from: selectedCalendarsURL(origin: origin, userId: userId)).map(Set.init)
        lock.lock()
        if selectedCalendarsCache[key] == nil {
            selectedCalendarsCache[key] = loaded.map(CachedCalendarSelection.restricted) ?? .unrestricted
        }
        let resolved = selectedCalendarsCache[key]
        lock.unlock()
        switch resolved {
        case .restricted(let set): return set
        case .unrestricted, .none: return nil
        }
    }

    func saveSelectedCalendarIds(_ ids: Set<String>?, origin: String, userId: String) {
        let key = accountKey(origin: origin, userId: userId)
        lock.lock()
        selectedCalendarsCache[key] = ids.map(CachedCalendarSelection.restricted) ?? .unrestricted
        lock.unlock()
        let url = selectedCalendarsURL(origin: origin, userId: userId)
        ioQueue.async { [weak self] in
            guard let self else { return }
            if let ids {
                self.writeAtomicallyOnIOQueue(Array(ids).sorted(), to: url)
            } else {
                try? self.fileManager.removeItem(at: url)
            }
        }
    }
}
