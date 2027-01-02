import Foundation
import Observation

/// Bounded, lazily-hydrated display title & embed cache for `[[task:<id>]]` and `[[inbox:<id>]]` links.
@MainActor
@Observable
final class EntityTitleIndex {
    @ObservationIgnored private let context: SessionContext

    /// Bounded cache mapping `"\(kind):\(id)"` (e.g. `"task:<uuid>"`, `"inbox:<uuid>"`) to resolved display titles.
    var resolvedEntityTitles: [String: String] = [:]
    private var resolvedTaskEmbeds: [String: ReportTaskEmbed] = [:]
    private var resolvedInboxEmbeds: [String: ReportInboxEmbed] = [:]

    @ObservationIgnored private var resolvedEntityTitleOrder: [String] = []
    @ObservationIgnored private var entityTitleInFlight = Set<String>()
    @ObservationIgnored private var entityTitleMissing = Set<String>()
    @ObservationIgnored private var entityTitlePendingQueue: [(kind: String, id: String, key: String)] = []
    @ObservationIgnored private var entityTitleActiveTasks: [String: Task<Void, Never>] = [:]

    private static let maxResolvedEntityTitles = 200
    private static let maxConcurrentEntityTitleFetches = 4
    private static let maxPendingEntityTitleQueue = 64

    init(context: SessionContext) {
        self.context = context
    }

    /// Lightweight per-chip lookup for `MarkdownDocumentView` so articles without entity links
    /// never read task/inbox arrays or allocate a full `ReportEmbeds` map during `body`.
    func resolvedEntityChip(
        kind: String,
        id: String,
        lookupTask: (String) -> VitalTask? = { _ in nil },
        lookupInbox: (String) -> InboxItem? = { _ in nil }
    ) -> (title: String, isDone: Bool)? {
        switch kind.lowercased() {
        case "task":
            if let task = lookupTask(id) {
                return (task.title, task.status == .done)
            }
            if let embed = resolvedTaskEmbeds[id] {
                return (embed.title, embed.status == .done)
            }
            if let title = resolvedEntityTitles["task:\(id)"] {
                return (title, false)
            }
            return nil
        case "inbox":
            if let item = lookupInbox(id) {
                return (item.title, false)
            }
            if let embed = resolvedInboxEmbeds[id] {
                return (embed.title, false)
            }
            if let title = resolvedEntityTitles["inbox:\(id)"] {
                return (title, false)
            }
            return nil
        default:
            return nil
        }
    }

    /// Lightweight O(1)/small lookup for `[[task:<id>]]` and `[[inbox:<id>]]` display titles
    /// without allocating a full `ReportEmbeds` dictionary on every SwiftUI body evaluation.
    func cachedEntityTitle(
        kind: String,
        id: String,
        lookupTask: (String) -> VitalTask? = { _ in nil },
        lookupInbox: (String) -> InboxItem? = { _ in nil },
        fallbackEmbeds: () -> ReportEmbeds? = { nil }
    ) -> String? {
        if let chip = resolvedEntityChip(kind: kind, id: id, lookupTask: lookupTask, lookupInbox: lookupInbox) {
            return chip.title
        }
        let lower = kind.lowercased()
        if lower == "task" {
            return fallbackEmbeds()?.tasks[id]?.title
        }
        if lower == "inbox" {
            return fallbackEmbeds()?.inbox[id]?.title
        }
        return nil
    }

    /// Lazily resolves display titles for `[[task:<id>]]` and `[[inbox:<id>]]` links not yet present in
    /// local caches, under a bounded concurrency cap (max 4 in-flight) and negative cache for missing IDs.
    func hydrateEntityTitles(
        for entities: [(kind: String, id: String)],
        isAlreadyCached: (String, String) -> Bool = { _, _ in false }
    ) {
        guard context.api != nil, context.isAuthenticated, context.online, !entities.isEmpty else { return }
        var enqueued = false
        for entity in entities {
            guard entityTitlePendingQueue.count < Self.maxPendingEntityTitleQueue else { break }
            let kind = entity.kind.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            let id = entity.id.trimmingCharacters(in: .whitespacesAndNewlines)
            guard (kind == "task" || kind == "inbox"), !id.isEmpty else { continue }
            let key = "\(kind):\(id)"
            if isAlreadyCached(kind, id) { continue }
            if entityTitleInFlight.contains(key)
                || entityTitleMissing.contains(key)
                || entityTitlePendingQueue.contains(where: { $0.key == key }) {
                continue
            }
            entityTitlePendingQueue.append((kind: kind, id: id, key: key))
            enqueued = true
        }
        if enqueued {
            pumpQueue()
        }
    }

    func recordTitle(
        kind: String,
        id: String,
        title: String,
        taskEmbed: ReportTaskEmbed? = nil,
        inboxEmbed: ReportInboxEmbed? = nil
    ) {
        storeResolvedEntityTitle(
            key: "\(kind.lowercased()):\(id)",
            title: title,
            taskEmbed: taskEmbed,
            inboxEmbed: inboxEmbed
        )
    }

    func syncTitle(
        kind: String,
        id: String,
        title: String,
        taskEmbed: ReportTaskEmbed? = nil,
        inboxEmbed: ReportInboxEmbed? = nil
    ) {
        let key = "\(kind):\(id)"
        guard resolvedEntityTitles[key] != nil else { return }
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        if resolvedEntityTitles[key] != trimmed {
            resolvedEntityTitles[key] = trimmed
        }
        if let taskEmbed, resolvedTaskEmbeds[id] != taskEmbed {
            resolvedTaskEmbeds[id] = taskEmbed
        }
        if let inboxEmbed, resolvedInboxEmbeds[id] != inboxEmbed {
            resolvedInboxEmbeds[id] = inboxEmbed
        }
    }

    func removeTitle(kind: String, id: String, markMissing: Bool = false) {
        let key = "\(kind):\(id)"
        if resolvedEntityTitles[key] != nil {
            resolvedEntityTitles.removeValue(forKey: key)
            resolvedEntityTitleOrder.removeAll { $0 == key }
        }
        if kind == "task" {
            if resolvedTaskEmbeds[id] != nil {
                resolvedTaskEmbeds.removeValue(forKey: id)
            }
        } else if kind == "inbox" {
            if resolvedInboxEmbeds[id] != nil {
                resolvedInboxEmbeds.removeValue(forKey: id)
            }
        }
        if markMissing {
            recordMissingEntityTitle(key)
        }
    }

    func clearMissing(kind: String, id: String) {
        entityTitleMissing.remove("\(kind.lowercased()):\(id)")
    }

    func clearMissingCache() {
        entityTitleMissing.removeAll()
    }

    func trimMemory() {
        entityTitleMissing.removeAll()
    }

    func clearForSignOut() {
        for work in entityTitleActiveTasks.values { work.cancel() }
        entityTitleActiveTasks.removeAll()
        entityTitlePendingQueue.removeAll()
        entityTitleInFlight.removeAll()
        entityTitleMissing.removeAll()
        resolvedEntityTitleOrder.removeAll()
        if !resolvedTaskEmbeds.isEmpty {
            resolvedTaskEmbeds = [:]
        }
        if !resolvedInboxEmbeds.isEmpty {
            resolvedInboxEmbeds = [:]
        }
        if !resolvedEntityTitles.isEmpty {
            resolvedEntityTitles = [:]
        }
    }

    // MARK: - Private Queue & Eviction

    private func pumpQueue() {
        guard let api = context.api, context.isAuthenticated, context.online else { return }
        let gen = context.sessionGeneration
        while entityTitleInFlight.count < Self.maxConcurrentEntityTitleFetches,
              !entityTitlePendingQueue.isEmpty {
            let next = entityTitlePendingQueue.removeFirst()
            guard resolvedEntityTitles[next.key] == nil,
                  !entityTitleInFlight.contains(next.key),
                  !entityTitleMissing.contains(next.key) else {
                continue
            }
            entityTitleInFlight.insert(next.key)
            let work = Task<Void, Never> { [weak self] in
                guard let self else { return }
                defer {
                    if self.context.isCurrentSession(gen) {
                        self.entityTitleInFlight.remove(next.key)
                        self.entityTitleActiveTasks.removeValue(forKey: next.key)
                        self.pumpQueue()
                    }
                }
                do {
                    if next.kind == "task" {
                        let task = try await api.getTask(id: next.id)
                        guard !Task.isCancelled, self.context.isCurrentSession(gen) else { return }
                        if task.deletedAt != nil {
                            self.recordMissingEntityTitle(next.key)
                        } else {
                            self.storeResolvedEntityTitle(
                                key: next.key,
                                title: task.title,
                                taskEmbed: ReportTaskEmbed(id: task.id, title: task.title, status: task.status, deletedAt: nil),
                                inboxEmbed: nil
                            )
                        }
                    } else if next.kind == "inbox" {
                        let item = try await api.getInbox(id: next.id)
                        guard !Task.isCancelled, self.context.isCurrentSession(gen) else { return }
                        if item.deletedAt != nil {
                            self.recordMissingEntityTitle(next.key)
                        } else {
                            self.storeResolvedEntityTitle(
                                key: next.key,
                                title: item.title,
                                taskEmbed: nil,
                                inboxEmbed: ReportInboxEmbed(id: item.id, title: item.title, status: item.status, deletedAt: nil)
                            )
                        }
                    }
                } catch let VitalError.server(status, _, _) where status == 404 || status == 410 {
                    guard !Task.isCancelled, self.context.isCurrentSession(gen) else { return }
                    self.recordMissingEntityTitle(next.key)
                } catch {
                    // Transient timeouts, 5xx, rate-limits, cancellations, or offline errors must NOT poison `entityTitleMissing`.
                    return
                }
            }
            entityTitleActiveTasks[next.key] = work
        }
    }

    private func storeResolvedEntityTitle(
        key: String,
        title: String,
        taskEmbed: ReportTaskEmbed?,
        inboxEmbed: ReportInboxEmbed?
    ) {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            recordMissingEntityTitle(key)
            return
        }
        if resolvedEntityTitles[key] == nil {
            resolvedEntityTitleOrder.append(key)
        }
        if resolvedEntityTitles[key] != trimmed {
            resolvedEntityTitles[key] = trimmed
        }
        if let taskEmbed, resolvedTaskEmbeds[taskEmbed.id] != taskEmbed {
            resolvedTaskEmbeds[taskEmbed.id] = taskEmbed
        }
        if let inboxEmbed, resolvedInboxEmbeds[inboxEmbed.id] != inboxEmbed {
            resolvedInboxEmbeds[inboxEmbed.id] = inboxEmbed
        }
        while resolvedEntityTitleOrder.count > Self.maxResolvedEntityTitles {
            let evicted = resolvedEntityTitleOrder.removeFirst()
            if resolvedEntityTitles[evicted] != nil {
                resolvedEntityTitles.removeValue(forKey: evicted)
            }
            if evicted.hasPrefix("task:") {
                let id = String(evicted.dropFirst(5))
                if resolvedTaskEmbeds[id] != nil {
                    resolvedTaskEmbeds.removeValue(forKey: id)
                }
            } else if evicted.hasPrefix("inbox:") {
                let id = String(evicted.dropFirst(6))
                if resolvedInboxEmbeds[id] != nil {
                    resolvedInboxEmbeds.removeValue(forKey: id)
                }
            }
        }
    }

    private func recordMissingEntityTitle(_ key: String) {
        entityTitleMissing.insert(key)
        if entityTitleMissing.count > 400 {
            entityTitleMissing.removeAll()
            entityTitleMissing.insert(key)
        }
    }
}
