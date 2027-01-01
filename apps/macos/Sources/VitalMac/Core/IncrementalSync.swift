import Foundation

/// Coalesce invalidations within one sign-in. A late completion from an old
/// connection cannot clear the new session's in-flight request or retry.
@MainActor
final class IncrementalSync {
    private var delay: Task<Void, Never>?
    private var activeSession: Int?
    private var needsAnotherPull = false

    func reset() {
        delay?.cancel()
        delay = nil
        activeSession = nil
        needsAnotherPull = false
    }

    func schedule(isSelfEcho: Bool, pull: @escaping @MainActor () async -> Void) {
        delay?.cancel()
        delay = Task { [weak self] in
            try? await Task.sleep(nanoseconds: isSelfEcho ? 1_200_000_000 : 250_000_000)
            guard let self, !Task.isCancelled else { return }
            self.delay = nil
            await pull()
        }
    }

    func begin(session: Int) -> Bool {
        if activeSession == session {
            needsAnotherPull = true
            return false
        }
        activeSession = session
        needsAnotherPull = false
        return true
    }

    func finish(session: Int) -> Bool {
        guard activeSession == session else { return false }
        activeSession = nil
        defer { needsAnotherPull = false }
        return needsAnotherPull
    }

    struct Batch {
        var cursor: String
        var tasks: [VitalTask] = []
        var inbox: [InboxItem] = []
        var reports: [ReportListItem] = []
    }

    /// Do not advance a persisted cursor if any intermediate page failed.
    func fetch(api: VitalAPI, since: String, session: Int) async throws -> Batch {
        var result = Batch(cursor: since)
        for page in 1...12 {
            let delta = try await api.getSyncChanges(since: result.cursor, limit: 200)
            guard activeSession == session, !Task.isCancelled else { throw CancellationError() }
            result.tasks.append(contentsOf: delta.tasks)
            result.inbox.append(contentsOf: delta.inbox)
            result.reports.append(contentsOf: delta.reports)
            let advanced = result.cursor != delta.nextSince
            result.cursor = delta.nextSince
            if !delta.truncated || !advanced { break }
            if page == 12 { needsAnotherPull = true }
        }
        return result
    }
}
