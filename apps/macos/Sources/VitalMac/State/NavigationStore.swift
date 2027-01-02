import Foundation
import Observation

enum VitalRootSheet: String, Identifiable, Sendable {
    case commandPalette
    case quickCreateTask
    case quickCreateInbox

    var id: String { rawValue }
}

/// Independently-observable navigation, sheet presentation, toast banner, and update check store.
@MainActor
@Observable
final class NavigationStore {
    typealias RootSheet = VitalRootSheet

    @ObservationIgnored private let context: SessionContext

    var activeSection: AppSection = .today
    var sidebarCollapsed: Bool = false
    var activeRootSheet: RootSheet? = nil
    var quickCreateInitialText: String = ""
    var quickCreatePendingMedia: [InboxMedia] = []
    var toast: ToastBanner? = nil

    var updateInfo: ReleaseUpdateInfo? = nil
    var checkingUpdate: Bool = false
    var updateStatusMessage: String? = nil

    var availableUpdate: ReleaseUpdateInfo? {
        get { updateInfo }
        set { updateInfo = newValue }
    }

    var checkingUpdates: Bool {
        get { checkingUpdate }
        set { checkingUpdate = newValue }
    }

    @ObservationIgnored private var pendingRootSheetTask: Task<Void, Never>?
    @ObservationIgnored private var toastDismissTask: Task<Void, Never>?

    init(context: SessionContext) {
        self.context = context
    }

    func presentRootSheet(_ sheet: RootSheet?) {
        pendingRootSheetTask?.cancel()
        pendingRootSheetTask = nil
        guard let sheet else {
            if activeRootSheet != nil {
                activeRootSheet = nil
            }
            return
        }
        if activeRootSheet == sheet {
            return
        }
        if activeRootSheet != nil {
            let gen = context.sessionGeneration
            activeRootSheet = nil
            pendingRootSheetTask = Task { @MainActor [weak self] in
                await Task.yield()
                guard !Task.isCancelled, let self, self.context.sessionGeneration == gen else { return }
                self.pendingRootSheetTask = nil
                self.activeRootSheet = sheet
            }
        } else {
            activeRootSheet = sheet
        }
    }

    var showCommandPalette: Bool {
        get { activeRootSheet == .commandPalette }
        set {
            if newValue {
                presentRootSheet(.commandPalette)
            } else if activeRootSheet == .commandPalette {
                presentRootSheet(nil)
            }
        }
    }

    var showQuickCreateTask: Bool {
        get { activeRootSheet == .quickCreateTask }
        set {
            if newValue {
                presentRootSheet(.quickCreateTask)
            } else if activeRootSheet == .quickCreateTask {
                presentRootSheet(nil)
            }
        }
    }

    var showQuickCreateInbox: Bool {
        get { activeRootSheet == .quickCreateInbox }
        set {
            if newValue {
                presentRootSheet(.quickCreateInbox)
            } else if activeRootSheet == .quickCreateInbox {
                presentRootSheet(nil)
            }
        }
    }

    func showToast(
        _ message: String,
        isError: Bool = false,
        actionLabel: String? = nil,
        onAction: (() -> Void)? = nil
    ) {
        toastDismissTask?.cancel()
        toast = ToastBanner(message: message, isError: isError, actionLabel: actionLabel, onAction: onAction)
        toastDismissTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 4_500_000_000)
            guard !Task.isCancelled else { return }
            self?.toast = nil
        }
    }

    func dismissToast() {
        toastDismissTask?.cancel()
        toastDismissTask = nil
        if toast != nil {
            toast = nil
        }
    }

    func checkForUpdates(silent: Bool = false) async {
        checkingUpdate = true
        if !silent {
            updateStatusMessage = nil
        }
        defer { checkingUpdate = false }
        do {
            if let info = try await UpdateChecker.checkForUpdates(transport: context.transport) {
                updateInfo = info
                updateStatusMessage = "发现新版本 \(info.version)"
            } else {
                updateInfo = nil
                if !silent {
                    updateStatusMessage = "当前已是最新版本（\(UpdateChecker.currentVersion)）"
                }
            }
        } catch {
            if !silent {
                updateStatusMessage = error.localizedDescription
            }
        }
    }

    func clearForSignOut() {
        toastDismissTask?.cancel()
        toastDismissTask = nil
        toast = nil
        presentRootSheet(nil)
        quickCreateInitialText = ""
        quickCreatePendingMedia = []
    }
}
