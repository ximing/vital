import AppKit
import AuthenticationServices
import CryptoKit
import Foundation
import Security

enum KeychainStore {
    private static let service = VitalProtocol.bundleIdentifier
    private static let account = "session-v1"
    private static let ioQueue = DispatchQueue(label: "plus.aimo.vital.mac.keychain", qos: .userInitiated)

    private static var baseQuery: [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
    }

    private static func writeOnQueue(_ session: StoredSession?) throws {
        guard let session else {
            let status = SecItemDelete(baseQuery as CFDictionary)
            guard status == errSecSuccess || status == errSecItemNotFound else {
                throw VitalError.keychain(status)
            }
            return
        }
        let encoded = try JSONEncoder().encode(session)
        let updateFields = [kSecValueData as String: encoded]
        var status = SecItemUpdate(baseQuery as CFDictionary, updateFields as CFDictionary)
        if status == errSecItemNotFound {
            var addQuery = baseQuery
            addQuery[kSecValueData as String] = encoded
            addQuery[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
            status = SecItemAdd(addQuery as CFDictionary, nil)
        }
        guard status == errSecSuccess else {
            throw VitalError.keychain(status)
        }
    }

    private static func readOnQueue() throws -> StoredSession? {
        var query = baseQuery
        query[kSecReturnData as String] = true
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data = result as? Data else {
            throw VitalError.keychain(status)
        }
        return try? JSONDecoder().decode(StoredSession.self, from: data)
    }

    static func readSession() throws -> StoredSession? {
        try ioQueue.sync {
            try readOnQueue()
        }
    }

    static func readSessionAsync() async -> StoredSession? {
        await withCheckedContinuation { continuation in
            ioQueue.async {
                let session = try? readOnQueue()
                continuation.resume(returning: session)
            }
        }
    }

    static func saveSessionAsync(_ session: StoredSession?) {
        ioQueue.async {
            try? writeOnQueue(session)
        }
    }

    static func saveSession(_ session: StoredSession?) throws {
        try ioQueue.sync {
            try writeOnQueue(session)
        }
    }

    static func flushSync() {
        ioQueue.sync {}
    }
}

enum PKCEHelper {
    static func randomHex(byteCount: Int = 32) -> String {
        var bytes = [UInt8](repeating: 0, count: byteCount)
        let status = SecRandomCopyBytes(kSecRandomDefault, byteCount, &bytes)
        if status != errSecSuccess {
            for i in 0..<byteCount { bytes[i] = UInt8.random(in: 0...255) }
        }
        return bytes.map { String(format: "%02x", $0) }.joined()
    }

    static func sha256Hex(_ input: String) -> String {
        let digest = SHA256.hash(data: Data(input.utf8))
        return digest.map { String(format: "%02x", $0) }.joined()
    }
}

@MainActor
final class OIDCAuthenticator: NSObject, ASWebAuthenticationPresentationContextProviding {
    // Matches server COOKIE_TTL_SECONDS (600s) + handoff grant (90s) + clock skew (5s).
    static let verifierTTL: TimeInterval = 695

    private var activeSession: ASWebAuthenticationSession?
    private(set) var lastVerifier: String?
    private(set) var lastOrigin: String?
    private var lastAttemptStartedAt: Date?
    weak var anchorWindow: NSWindow?

    var hasActiveWebAuthSession: Bool {
        activeSession != nil
    }

    private func expirePendingAttemptIfNeeded(now: Date = Date()) -> Bool {
        guard let startedAt = lastAttemptStartedAt else {
            if lastVerifier != nil || lastOrigin != nil {
                lastVerifier = nil
                lastOrigin = nil
                return true
            }
            return false
        }
        if now.timeIntervalSince(startedAt) > Self.verifierTTL {
            lastVerifier = nil
            lastOrigin = nil
            lastAttemptStartedAt = nil
            return true
        }
        return false
    }

    func clearPendingAttempt() {
        cancel()
        lastVerifier = nil
        lastOrigin = nil
        lastAttemptStartedAt = nil
    }

    func seedPendingAttemptForTesting(verifier: String, origin: String, startedAt: Date) {
        lastVerifier = verifier
        lastOrigin = origin
        lastAttemptStartedAt = startedAt
    }

    func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor {
        anchorWindow ?? NSApp.keyWindow ?? NSApp.windows.first ?? NSWindow()
    }

    /// Starts unified OIDC login via `/api/auth/oidc/start?client=macos&challenge=...` (no `/v1`)
    /// and redeems the returned 8-digit code via `/api/v1/auth/oidc/mobile-exchange`.
    func signIn(origin: String, transport: URLSession = VitalAPI.defaultSession) async throws -> AuthResponse {
        cancel()
        let cleanOrigin = try VitalProtocol.normalizedOrigin(origin)
        let verifier = PKCEHelper.randomHex(byteCount: 32)
        let challenge = PKCEHelper.sha256Hex(verifier)

        var components = URLComponents(string: "\(cleanOrigin)/api/auth/oidc/start")
        components?.queryItems = [
            URLQueryItem(name: "client", value: "macos"),
            URLQueryItem(name: "challenge", value: challenge),
        ]
        guard let startURL = components?.url else {
            throw VitalError.invalidURL
        }

        self.lastVerifier = verifier
        self.lastOrigin = cleanOrigin
        self.lastAttemptStartedAt = Date()

        let callbackURL: URL = try await withCheckedThrowingContinuation { continuation in
            let session = ASWebAuthenticationSession(
                url: startURL,
                callbackURLScheme: VitalProtocol.urlScheme
            ) { [weak self] url, error in
                Task { @MainActor in
                    self?.activeSession = nil
                    if let error = error as? ASWebAuthenticationSessionError,
                       error.code == .canceledLogin {
                        continuation.resume(throwing: VitalError.cancelled)
                        return
                    }
                    if let error {
                        continuation.resume(throwing: VitalError.network(error.localizedDescription))
                        return
                    }
                    guard let url else {
                        continuation.resume(throwing: VitalError.server(status: 401, code: nil, message: "登录回调为空"))
                        return
                    }
                    continuation.resume(returning: url)
                }
            }
            session.presentationContextProvider = self
            session.prefersEphemeralWebBrowserSession = true
            self.activeSession = session
            if !session.start() {
                self.activeSession = nil
                self.lastVerifier = nil
                self.lastOrigin = nil
                self.lastAttemptStartedAt = nil
                continuation.resume(throwing: VitalError.network("无法启动系统统一登录窗口。"))
            }
        }

        guard let code = VitalProtocol.extractOidcCode(from: callbackURL) else {
            _ = expirePendingAttemptIfNeeded()
            throw VitalError.server(status: 401, code: nil, message: "统一登录未能完成，请重试或使用邮箱/扫码登录。")
        }

        let api = VitalAPI(origin: cleanOrigin, transport: transport)
        let response = try await api.exchangeOidcMobile(code: code, verifier: verifier)
        if self.lastVerifier == verifier {
            self.lastVerifier = nil
            self.lastOrigin = nil
            self.lastAttemptStartedAt = nil
        }
        return response
    }

    func redeemManualCode(_ rawCode: String, transport: URLSession = VitalAPI.defaultSession) async throws -> AuthResponse {
        let code = rawCode.trimmingCharacters(in: .whitespacesAndNewlines)
        guard code.range(of: #"^[0-9]{8}\z"#, options: .regularExpression) != nil else {
            throw VitalError.server(status: 400, code: nil, message: "请输入 8 位数字登录码。")
        }
        if expirePendingAttemptIfNeeded() {
            cancel()
            throw VitalError.server(status: 401, code: nil, message: "本次统一登录已过期，请重新点击「使用统一账号登录」。")
        }
        guard let verifier = lastVerifier, let origin = lastOrigin else {
            throw VitalError.server(status: 401, code: nil, message: "请先点击「使用统一账号登录」发起本次登录。")
        }
        cancel()
        let api = VitalAPI(origin: origin, transport: transport)
        let response = try await api.exchangeOidcMobile(code: code, verifier: verifier)
        if self.lastVerifier == verifier {
            self.lastVerifier = nil
            self.lastOrigin = nil
            self.lastAttemptStartedAt = nil
        }
        return response
    }

    func cancel() {
        activeSession?.cancel()
        activeSession = nil
    }
}
