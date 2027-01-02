import AppKit
import Foundation
import Observation

/// Reusable `@MainActor` save-lifecycle coordinator shared across `TaskDetailEditor`,
/// `ReportEditorPane`, and `InboxEditorPane`.
/// Unifies IME commit, debounced `EditorAutoSave` scheduling, `editVersion` tracking,
/// in-flight save coalescing (`saving`, `pendingSaveAfterInFlight`, `pendingSaveEnforceVersion`,
/// `pendingSaveSilent`, `pendingSaveShowErrorToast`), and `hydrationToken` guards.
@MainActor
@Observable
final class DocumentSaveCoordinator {
    struct PendingSave {
        let enforceVersion: Bool
        let silent: Bool
        let showErrorToast: Bool?
    }

    // MARK: - Observed UI State
    var saving: Bool = false
    var dirty: Bool = false
    var recoveredDraft: Bool = false

    // MARK: - Non-UI Lifecycle State
    @ObservationIgnored private(set) var isHydrating: Bool = false
    @ObservationIgnored private var hydrationToken: Int = 0
    @ObservationIgnored private(set) var editVersion: Int = 0
    @ObservationIgnored private let autoSave = EditorAutoSave()
    @ObservationIgnored var editingSession: Int?
    @ObservationIgnored private(set) var isDisappeared: Bool = false
    @ObservationIgnored var lastDraftSavedAt: Date? = nil

    @ObservationIgnored private(set) var pendingSaveAfterInFlight: Bool = false
    @ObservationIgnored private(set) var pendingSaveEnforceVersion: Bool = true
    @ObservationIgnored private(set) var pendingSaveSilent: Bool = true
    @ObservationIgnored private(set) var pendingSaveShowErrorToast: Bool? = nil

    init(
        sessionGeneration: Int? = nil,
        isHydrating: Bool = true,
        recoveredDraft: Bool = false
    ) {
        self.editingSession = sessionGeneration
        self.isHydrating = isHydrating
        self.recoveredDraft = recoveredDraft
    }

    // MARK: - Session & Visibility

    func markAppeared(sessionGeneration: Int) {
        editingSession = sessionGeneration
        isDisappeared = false
    }

    func markVisible() {
        isDisappeared = false
    }

    func markDisappeared() {
        isDisappeared = true
        autoSave.cancel()
    }

    func isSessionValid(_ currentGeneration: Int) -> Bool {
        editingSession == currentGeneration
    }

    // MARK: - IME Commit

    static func commitActiveIME(resignFirstResponder: Bool = false) {
        VitalMarkdownEditorRegistry.commitActiveIME()
        if resignFirstResponder {
            NSApp.keyWindow?.makeFirstResponder(nil)
        }
    }

    func commitActiveIME(resignFirstResponder: Bool = false) {
        Self.commitActiveIME(resignFirstResponder: resignFirstResponder)
    }

    // MARK: - Hydration Guard

    /// Runs `body` while `isHydrating == true` and clears `isHydrating` on the next main-queue turn
    /// only when no newer hydration has superseded this token.
    func performHydration(
        _ body: () -> Void,
        onLatestFinish: (@MainActor () -> Void)? = nil,
        onAlwaysFinish: (@MainActor () -> Void)? = nil
    ) {
        hydrationToken += 1
        let token = hydrationToken
        isHydrating = true
        body()
        DispatchQueue.main.async { [weak self] in
            if let self, self.hydrationToken == token {
                self.isHydrating = false
                onLatestFinish?()
            }
            onAlwaysFinish?()
        }
    }

    // MARK: - Edit & Auto-Save Tracking

    func markEdited() {
        editVersion += 1
    }

    func scheduleAutoSave(after nanoseconds: UInt64, save: @escaping @MainActor () async -> Void) {
        autoSave.schedule(after: nanoseconds, save: save)
    }

    func cancelAutoSave() {
        autoSave.cancel()
    }

    // MARK: - In-Flight Save Coalescing

    func coalescePendingSave(
        enforceVersion: Bool = true,
        silent: Bool = true,
        showErrorToast: Bool? = nil
    ) {
        if pendingSaveAfterInFlight {
            let existingWantsErrorToast = (pendingSaveShowErrorToast == true) || (pendingSaveShowErrorToast == nil && !pendingSaveSilent)
            let incomingWantsErrorToast = (showErrorToast == true) || (showErrorToast == nil && !silent)
            pendingSaveEnforceVersion = pendingSaveEnforceVersion && enforceVersion
            pendingSaveSilent = pendingSaveSilent && silent
            if existingWantsErrorToast || incomingWantsErrorToast {
                pendingSaveShowErrorToast = true
            } else if pendingSaveShowErrorToast == nil {
                pendingSaveShowErrorToast = showErrorToast
            }
        } else {
            pendingSaveAfterInFlight = true
            pendingSaveEnforceVersion = enforceVersion
            pendingSaveSilent = silent
            pendingSaveShowErrorToast = showErrorToast
        }
    }

    func takePendingSave() -> PendingSave? {
        guard pendingSaveAfterInFlight else { return nil }
        let pending = PendingSave(
            enforceVersion: pendingSaveEnforceVersion,
            silent: pendingSaveSilent,
            showErrorToast: pendingSaveShowErrorToast
        )
        resetPendingSave()
        return pending
    }

    func resetPendingSave() {
        pendingSaveAfterInFlight = false
        pendingSaveEnforceVersion = true
        pendingSaveSilent = true
        pendingSaveShowErrorToast = nil
    }

    func isSaveCurrent(sentVersion: Int) -> Bool {
        editVersion == sentVersion && !pendingSaveAfterInFlight
    }

    func markClean() {
        dirty = false
        recoveredDraft = false
        lastDraftSavedAt = nil
    }
}
