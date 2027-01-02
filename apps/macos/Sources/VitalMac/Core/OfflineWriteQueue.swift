import Foundation
import Observation

/// Views reading the queue subscribe to these two properties directly. Retry
/// bookkeeping stays private and cannot invalidate unrelated editors.
@MainActor
@Observable
final class OfflineWriteQueue {
    private(set) var items: [OfflineOperation] = []
    private(set) var isFlushing = false

    @ObservationIgnored var onError: ((String) -> Void)?
    @ObservationIgnored private var account: (origin: String, userId: String)?
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var mutationSequence = 0
    @ObservationIgnored private var sendingID: String?
    @ObservationIgnored private var nextRetry: Date?
    @ObservationIgnored private var backoffAttempt = 0
    private let storage: AccountStore

    struct Result {
        var succeeded = 0
        var failed = 0
    }

    init(storage: AccountStore) {
        self.storage = storage
    }

    func bind(to session: StoredSession?) {
        generation += 1
        mutationSequence &+= 1
        sendingID = nil
        isFlushing = false
        resetBackoff()
        account = session.map { ($0.origin, $0.user.id) }
        items = account.map { storage.loadOfflineQueue(origin: $0.origin, userId: $0.userId) } ?? []
    }

    private func resetBackoff() {
        nextRetry = nil
        backoffAttempt = 0
    }

    var readyToFlush: Bool {
        !isFlushing && (nextRetry.map { $0 <= Date() } ?? true) && items.contains { $0.requiresReview != true }
    }

    @discardableResult
    private func persist(_ next: [OfflineOperation]) -> Bool {
        guard let account else { return false }
        guard storage.saveOfflineQueue(next, origin: account.origin, userId: account.userId) else {
            onError?("无法写入离线队列，请检查磁盘空间和权限后重试")
            return false
        }
        mutationSequence &+= 1
        items = next
        if next.isEmpty { resetBackoff() }
        return true
    }

    func enqueue(_ op: OfflineOperation) -> Bool {
        var next = items
        // Coalesce opposing toggles only while they have not left the queue.
        if let targetId = op.targetId,
           let idx = next.lastIndex(where: {
               $0.targetId == targetId && $0.id != sendingID && $0.requiresReview != true &&
               ((op.kind == .uncompleteTask && $0.kind == .completeTask)
                || (op.kind == .completeTask && $0.kind == .uncompleteTask))
           }) {
            next.remove(at: idx)
        } else {
            next.append(op)
        }
        guard persist(next) else { return false }
        resetBackoff()
        return true
    }

    @discardableResult
    func discard(id: String) -> Bool {
        guard sendingID != id else {
            onError?("该操作正在补传，请稍后再试")
            return false
        }
        return persist(items.filter { $0.id != id })
    }

    /// Only explicit user action can release a permanent failure for replay.
    @discardableResult
    func prepareRetry(_ edited: OfflineOperation) -> Bool {
        guard !isFlushing,
              let idx = items.firstIndex(where: { $0.id == edited.id && $0.requiresReview == true })
        else { return false }
        var next = items
        next[idx] = edited
        next[idx].requiresReview = nil
        next[idx].lastError = nil
        guard persist(next) else { return false }
        resetBackoff()
        return true
    }

    /// A sign-in during replay invalidates this batch. Items added by the user
    /// while awaiting the server keep their position for the next pass.
    func flush(using api: VitalAPI, timeZone: TimeZone, force: Bool) async -> Result? {
        guard account != nil, !isFlushing else { return nil }
        if force { resetBackoff() }
        guard readyToFlush else { return nil }
        let gen = generation
        isFlushing = true
        defer {
            if generation == gen {
                sendingID = nil
                isFlushing = false
            }
        }

        let batchIds = items.filter { $0.requiresReview != true }.map(\.id)
        var result = Result()
        var hitTransientFailure = false

        for opId in batchIds {
            guard generation == gen, !Task.isCancelled else { return nil }
            guard let op = items.first(where: { $0.id == opId }) else { continue }
            sendingID = opId
            var failure: String?
            do {
                try await op.replay(using: api, timeZone: timeZone)
            } catch VitalError.cancelled {
                break
            } catch VitalError.unauthorized {
                break
            } catch let VitalError.server(status, _, msg) where (400...499).contains(status) && ![408, 425, 429].contains(status) {
                failure = msg
            } catch VitalError.conflict(let msg) {
                failure = msg
            } catch {
                hitTransientFailure = true
                failure = error.localizedDescription
            }

            guard generation == gen else { return nil }
            // Other operations can have been added or removed during the await.
            guard let idx = items.firstIndex(where: { $0.id == opId }) else {
                sendingID = nil
                continue
            }
            let previousItems = items
            var next = items
            if let failure {
                next[idx].attempts += 1
                next[idx].lastError = failure
                next[idx].requiresReview = !hitTransientFailure
                if !hitTransientFailure { result.failed += 1 }
            } else {
                next.remove(at: idx)
                result.succeeded += 1
            }
            guard let activeAccount = account else {
                sendingID = nil
                return nil
            }
            // Update in-memory items before awaiting disk persistence so concurrent synchronous
            // enqueue/discard calls layer cleanly on top of the committed state along serial ioQueue.
            items = next
            let seqBefore = mutationSequence
            let saved = await storage.saveOfflineQueueAsync(next, origin: activeAccount.origin, userId: activeAccount.userId)
            guard generation == gen else { return nil }
            sendingID = nil
            if !saved {
                // Only roll back if no subsequent synchronous write succeeded on top of `next`.
                if mutationSequence == seqBefore {
                    var restored = previousItems
                    if idx < restored.count && restored[idx].id == opId {
                        restored[idx].requiresReview = true
                        restored[idx].lastError = "队列写入失败，请核对服务器上的结果"
                    }
                    items = restored
                    onError?("无法写入离线队列，请检查磁盘空间和权限后重试")
                    return nil
                }
            } else if items.isEmpty {
                resetBackoff()
            }
            if hitTransientFailure { break }
        }

        guard generation == gen else { return nil }
        if hitTransientFailure {
            backoffAttempt += 1
            let backoffSeconds = min(900.0, 20.0 * pow(2.0, Double(min(backoffAttempt - 1, 6))))
            nextRetry = Date().addingTimeInterval(backoffSeconds)
        } else {
            resetBackoff()
        }

        return result
    }
}
