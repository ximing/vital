import Foundation

/// Only waiting for the next edit is cancellable. A save already submitted to
/// the server must finish, even when the editor cancels its pending timer.
@MainActor
final class EditorAutoSave {
    private var timer: Task<Void, Never>?

    func schedule(after nanoseconds: UInt64, save: @escaping @MainActor () async -> Void) {
        cancel()
        timer = Task { [weak self] in
            do {
                try await Task.sleep(nanoseconds: nanoseconds)
            } catch {
                return
            }
            guard let self, !Task.isCancelled else { return }
            self.timer = nil
            await save()
        }
    }

    func cancel() {
        timer?.cancel()
        timer = nil
    }

    deinit { timer?.cancel() }
}
