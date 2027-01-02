import AppKit
import Foundation
import Observation

/// Lightweight snapshot for the low-memory Desktop Widget panel.
@MainActor
@Observable
final class VitalWidgetState {
    enum CaptureTarget: String, CaseIterable, Identifiable {
        case task = "待办"
        case inbox = "收集"
        var id: String { rawValue }
    }

    var isAuthenticated: Bool = false
    var todayTasks: [VitalTask] = []
    var nextEvent: CalendarInstance?
    var todayRemainingCount: Int = 0
    var inboxPendingCount: Int = 0
    var composeMode: Bool = false
    @ObservationIgnored private(set) var editVersion = 0
    var captureTarget: CaptureTarget = .task {
        didSet { if oldValue != captureTarget { editVersion += 1 } }
    }
    var quickInputText: String = "" {
        didSet { if oldValue != quickInputText { editVersion += 1 } }
    }
    var saving: Bool = false
    var statusMessage: String?
    var composeFocusNonce: Int = 0
}

typealias SyncSocketState = SyncSocketClient.ConnectionState

/// Immutable snapshot of the active authenticated session passed across async boundaries.
struct SessionScope: Sendable {
    let generation: Int
    let origin: String
    let userId: String
    let api: VitalAPI
}

/// Shared cross-store runtime state, service container, and session/auth lifecycle coordinator.
@MainActor
@Observable
final class SessionContext {
    // MARK: - Observed Session & Connection State

    var session: StoredSession? {
        didSet {
            let next: TimeZone
            if let tzId = session?.user.timezone, let tz = TimeZone(identifier: tzId) {
                next = tz
            } else {
                next = .current
            }
            if userTimeZone != next {
                userTimeZone = next
                onTimeZoneChanged?()
            } else if oldValue?.user.notifications != session?.user.notifications {
                onNotificationPrefsChanged?()
            }
        }
    }
    private(set) var userTimeZone: TimeZone = .current
    var originInput: String = VitalProtocol.defaultOrigin
    var oidcAvailable: Bool = true
    var authLoading: Bool = false
    var authError: String?
    var online: Bool = true
    var wsState: SyncSocketState = .disconnected
    var currentDayKey: String = VitalDate.ymd()
    var overdueBoundaryTick: Int = 0

    var isAuthenticated: Bool { session != nil }
    var hasActiveWebAuthSession: Bool { oidcAuthenticator.hasActiveWebAuthSession }
    var weekStartsOnMonday: Bool { (session?.user.weekStartsOn ?? 1) == 1 }

    // MARK: - Non-Observed Runtime & Services

    @ObservationIgnored let transport: URLSession
    @ObservationIgnored var api: VitalAPI?
    @ObservationIgnored var sessionGeneration: Int = 0
    @ObservationIgnored var sessionPersistedToKeychain: Bool = false
    @ObservationIgnored var windowVisible: Bool = false
    @ObservationIgnored var asleep: Bool = false
    @ObservationIgnored var lastLocalMutationAt: Date?
    @ObservationIgnored var lastKnownYMD: String = VitalDate.ymd()

    @ObservationIgnored let accountStore: AccountStore
    @ObservationIgnored let offlineWrites: OfflineWriteQueue
    @ObservationIgnored let syncSocket = SyncSocketClient()
    @ObservationIgnored let notificationEngine = NotificationEngine()
    @ObservationIgnored let calendarService = CalendarSyncService()
    @ObservationIgnored let oidcAuthenticator = OIDCAuthenticator()
    @ObservationIgnored let widget = VitalWidgetState()
    @ObservationIgnored let persistPreferences: Bool

    // MARK: - Cross-Store Hooks

    @ObservationIgnored var onShowToast: ((String, Bool, String?, (() -> Void)?) -> Void)?
    @ObservationIgnored var onSessionExpired: (() -> Void)?
    @ObservationIgnored var onPurgeUICaches: (() -> Void)? = {
        RemoteImageCache.shared.clear()
        URLCache.shared.removeAllCachedResponses()
    }
    @ObservationIgnored var onTimeZoneChanged: (() -> Void)?
    @ObservationIgnored var onNotificationPrefsChanged: (() -> Void)?
    @ObservationIgnored var onDraftsClearedWhileWindowHidden: (() -> Void)?
    @ObservationIgnored var hasFlushableUnsavedWork: (() -> Bool)?
    @ObservationIgnored var onActivateSession: ((StoredSession, Bool, Bool) -> Void)?
    @ObservationIgnored var onClearAllDomainStores: (() -> Void)?

    init(
        transport: URLSession = VitalAPI.defaultSession,
        baseStorageDirectory: URL? = nil,
        persistPreferences: Bool = true
    ) {
        self.transport = transport
        self.persistPreferences = persistPreferences
        self.accountStore = AccountStore(baseDirectory: baseStorageDirectory)
        self.offlineWrites = OfflineWriteQueue(storage: accountStore)

        if persistPreferences {
            self.originInput = UserDefaults.standard.string(forKey: "vital.origin") ?? VitalProtocol.defaultOrigin
        }

        offlineWrites.onError = { [weak self] message in
            self?.showToast(message, isError: true)
        }
        accountStore.setIssueHandler { [weak self] url, issue in
            guard let self, let session = self.session else { return }
            let directory = self.accountStore.accountDirectory(origin: session.origin, userId: session.user.id)
            guard directory.path == url.deletingLastPathComponent().path else { return }
            let message: String
            switch issue {
            case .unreadable: message = "无法读取本机数据，已保护原文件。请检查磁盘权限。"
            case .incompatible: message = "部分本机数据无法解析。已恢复可读记录并保留原件。"
            case .writeFailed: message = "本机数据写入失败，请检查磁盘空间和权限后重试。"
            }
            self.showToast(message, isError: true, actionLabel: "打开目录") { [weak self] in
                guard self?.session?.origin == session.origin, self?.session?.user.id == session.user.id else { return }
                NSWorkspace.shared.open(directory)
            }
        }
    }

    // MARK: - Helpers

    func currentScope() -> SessionScope? {
        guard let session, let api else { return nil }
        return SessionScope(
            generation: sessionGeneration,
            origin: session.origin,
            userId: session.user.id,
            api: api
        )
    }

    func isCurrentSession(_ gen: Int) -> Bool {
        sessionGeneration == gen
    }

    func showToast(
        _ message: String,
        isError: Bool = false,
        actionLabel: String? = nil,
        onAction: (() -> Void)? = nil
    ) {
        onShowToast?(message, isError, actionLabel, onAction)
    }

    func markLocalMutation() {
        lastLocalMutationAt = Date()
    }

    func isValidationError(_ error: Error) -> Bool {
        if case let VitalError.server(status, _, _) = error, (400..<500).contains(status) {
            return true
        }
        return false
    }

    func purgeUICaches() {
        onPurgeUICaches?()
    }

    func notifyDraftsClearedIfWindowHidden() {
        if !windowVisible && !(hasFlushableUnsavedWork?() ?? false) {
            onDraftsClearedWhileWindowHidden?()
        }
    }

    @discardableResult
    func flushDraftsSync() -> Bool {
        let saved = accountStore.flushAllSync()
        if persistPreferences {
            KeychainStore.flushSync()
        }
        return saved
    }

    func syncCurrentDayKey(now: Date = Date()) {
        let todayKey = VitalDate.ymd(now, timeZone: userTimeZone)
        lastKnownYMD = todayKey
        if currentDayKey != todayKey {
            currentDayKey = todayKey
        }
    }

    func applyUpdatedUserProfile(_ updated: UserProfile) {
        guard var current = session else { return }
        if current.user != updated {
            current.user = updated
            session = current
            if sessionPersistedToKeychain {
                KeychainStore.saveSessionAsync(current)
            }
        }
        syncCurrentDayKey()
    }

    // MARK: - Session & Auth Lifecycle

    func restoreSessionOnLaunch() async {
        let gen = sessionGeneration
        Task { await probeOidcAvailability() }
        guard let stored = await KeychainStore.readSessionAsync() else { return }
        guard sessionGeneration == gen, session == nil else { return }
        // Start WebSocket, bootstrap data, and keep persisting future refreshed tokens — only skip redundant initial Keychain write.
        onActivateSession?(stored, true, false)
    }

    /// Initializes core session state, Keychain persistence, API client, and notification/offline bindings.
    func bindActivatedSession(
        _ newSession: StoredSession,
        persistToKeychain: Bool,
        writeInitialKeychain: Bool
    ) -> (generation: Int, client: VitalAPI) {
        accountStore.flushAllSync()
        oidcAuthenticator.clearPendingAttempt()
        sessionGeneration += 1
        let gen = sessionGeneration
        if session != nil {
            syncSocket.stop()
            api?.invalidateRefreshToken()
            onClearAllDomainStores?()
        }

        let shouldPersistKeychain = persistToKeychain && persistPreferences
        sessionPersistedToKeychain = shouldPersistKeychain
        session = newSession
        syncCurrentDayKey()
        originInput = newSession.origin
        if persistPreferences {
            UserDefaults.standard.set(newSession.origin, forKey: "vital.origin")
        }
        if shouldPersistKeychain && writeInitialKeychain {
            KeychainStore.saveSessionAsync(newSession)
        }

        let client = VitalAPI(
            origin: newSession.origin,
            accessToken: newSession.accessToken,
            refreshToken: newSession.refreshToken,
            transport: transport,
            onSessionRefreshed: { [weak self] auth in
                Task { @MainActor in
                    guard let self, self.sessionGeneration == gen, var current = self.session else { return }
                    current.accessToken = auth.tokens.accessToken
                    if let rt = auth.tokens.refreshToken, !rt.isEmpty {
                        current.refreshToken = rt
                    }
                    current.user = auth.user
                    self.session = current
                    if shouldPersistKeychain {
                        KeychainStore.saveSessionAsync(current)
                    }
                }
            },
            onAuthInvalidated: { [weak self] in
                Task { @MainActor in
                    guard let self, self.sessionGeneration == gen else { return }
                    self.handleSessionExpired()
                }
            }
        )
        api = client
        widget.isAuthenticated = true
        offlineWrites.bind(to: newSession)
        notificationEngine.activeAccountScope = "\(newSession.origin.lowercased())|\(newSession.user.id)"
        notificationEngine.loadShownKeys(
            accountStore.loadShownNotificationKeys(origin: newSession.origin, userId: newSession.user.id)
        )
        return (gen, client)
    }

    func refreshUserProfile() async {
        guard let api, session != nil else { return }
        let gen = sessionGeneration
        if let profile = try? await api.me(), sessionGeneration == gen {
            applyUpdatedUserProfile(profile)
        }
    }

    func probeOidcAvailability() async {
        guard let origin = try? VitalProtocol.normalizedOrigin(originInput) else { return }
        let anon = VitalAPI(origin: origin, transport: transport)
        if let status = try? await anon.getOidcStatus() {
            oidcAvailable = status.enabled
        }
    }

    func signInWithOIDC() async {
        authLoading = true
        authError = nil
        defer { authLoading = false }
        do {
            let origin = try VitalProtocol.normalizedOrigin(originInput)
            let response = try await oidcAuthenticator.signIn(origin: origin, transport: transport)
            let stored = StoredSession(
                origin: origin,
                accessToken: response.tokens.accessToken,
                refreshToken: response.tokens.refreshToken ?? "",
                user: response.user
            )
            onActivateSession?(stored, true, true)
        } catch VitalError.cancelled {
            authError = nil
        } catch {
            authError = error.localizedDescription
        }
    }

    func redeemManualOIDCCode(_ code: String) async {
        authLoading = true
        authError = nil
        defer { authLoading = false }
        do {
            let fallbackOrigin = try VitalProtocol.normalizedOrigin(originInput)
            let targetOrigin = oidcAuthenticator.lastOrigin ?? fallbackOrigin
            let response = try await oidcAuthenticator.redeemManualCode(code, transport: transport)
            let stored = StoredSession(
                origin: targetOrigin,
                accessToken: response.tokens.accessToken,
                refreshToken: response.tokens.refreshToken ?? "",
                user: response.user
            )
            onActivateSession?(stored, true, true)
        } catch {
            authError = error.localizedDescription
        }
    }

    func handleIncomingOidcURL(_ url: URL) {
        guard !isAuthenticated, !oidcAuthenticator.hasActiveWebAuthSession else { return }
        guard let code = VitalProtocol.extractOidcCode(from: url) else { return }
        Task { await redeemManualOIDCCode(code) }
    }

    func signInWithPassword(email: String, password: String) async {
        authLoading = true
        authError = nil
        defer { authLoading = false }
        do {
            let origin = try VitalProtocol.normalizedOrigin(originInput)
            let anon = VitalAPI(origin: origin, transport: transport)
            let response = try await anon.login(
                email: email.trimmingCharacters(in: .whitespacesAndNewlines),
                password: password
            )
            let stored = StoredSession(
                origin: origin,
                accessToken: response.tokens.accessToken,
                refreshToken: response.tokens.refreshToken ?? "",
                user: response.user
            )
            onActivateSession?(stored, true, true)
        } catch {
            authError = error.localizedDescription
        }
    }

    func createQrLoginTicket() async throws -> QrLoginTicket {
        let origin = try VitalProtocol.normalizedOrigin(originInput)
        let anon = VitalAPI(origin: origin, transport: transport)
        return try await anon.createQrLogin()
    }

    func pollQrLoginTicket(_ ticket: QrLoginTicket) async throws -> String {
        let origin = try VitalProtocol.normalizedOrigin(originInput)
        let anon = VitalAPI(origin: origin, transport: transport)
        let resp = try await anon.pollQrLogin(id: ticket.id, secret: ticket.secret)
        if resp.status == "confirmed", let user = resp.user, let tokens = resp.tokens {
            let stored = StoredSession(
                origin: origin,
                accessToken: tokens.accessToken,
                refreshToken: tokens.refreshToken ?? "",
                user: user
            )
            onActivateSession?(stored, true, true)
        }
        return resp.status
    }

    func signOut() async {
        accountStore.flushAllSync()
        oidcAuthenticator.clearPendingAttempt()
        let shouldClearKeychain = sessionPersistedToKeychain
        sessionGeneration += 1
        let currentSession = session
        let client = api
        syncSocket.stop()
        client?.invalidateRefreshToken()
        onClearAllDomainStores?()
        if shouldClearKeychain {
            do {
                try KeychainStore.saveSession(nil)
            } catch {
                showToast("清除钥匙串登录态失败：\(error.localizedDescription)", isError: true)
            }
        }
        if let rt = currentSession?.refreshToken, !rt.isEmpty {
            try? await client?.logout(refreshToken: rt)
        }
    }

    func handleSessionExpired() {
        accountStore.flushAllSync()
        oidcAuthenticator.clearPendingAttempt()
        let shouldClearKeychain = sessionPersistedToKeychain
        sessionGeneration += 1
        let client = api
        syncSocket.stop()
        client?.invalidateRefreshToken()
        onClearAllDomainStores?()
        if shouldClearKeychain {
            do {
                try KeychainStore.saveSession(nil)
            } catch {
                showToast("清除钥匙串登录态失败：\(error.localizedDescription)", isError: true)
            }
        }
        authError = "登录会话已失效，请重新登录。"
        onSessionExpired?()
    }

    func clearForSignOut() {
        sessionPersistedToKeychain = false
        lastLocalMutationAt = nil
        notificationEngine.reset()
        purgeUICaches()
        accountStore.clearInMemoryCaches()
        session = nil
        api = nil
        offlineWrites.bind(to: nil)
        widget.saving = false
        widget.isAuthenticated = false
        widget.todayTasks = []
        widget.nextEvent = nil
        widget.todayRemainingCount = 0
        widget.inboxPendingCount = 0
        widget.composeMode = false
        widget.quickInputText = ""
        widget.statusMessage = nil
    }

    func openWebInBrowser() {
        let base = session?.origin ?? originInput
        if let clean = try? VitalProtocol.normalizedOrigin(base), let url = URL(string: clean) {
            NSWorkspace.shared.open(url)
        }
    }
}
