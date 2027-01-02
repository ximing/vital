import Foundation

// MARK: - Auth, OIDC, QR & User Profile

extension VitalAPI {
    func getOidcStatus() async throws -> OidcStatusResponse {
        try await request(path: "/api/auth/oidc/status", auth: false)
    }

    func exchangeOidcMobile(code: String, verifier: String) async throws -> AuthResponse {
        try await request(
            method: "POST",
            path: "/api/v1/auth/oidc/mobile-exchange",
            bodyDict: ["code": code, "verifier": verifier],
            auth: false
        )
    }

    func login(email: String, password: String) async throws -> AuthResponse {
        try await request(
            method: "POST",
            path: "/api/v1/auth/login",
            bodyDict: ["email": email, "password": password],
            auth: false
        )
    }

    func createQrLogin() async throws -> QrLoginTicket {
        try await request(method: "POST", path: "/api/v1/auth/qr", bodyDict: [:], auth: false)
    }

    func pollQrLogin(id: String, secret: String) async throws -> QrLoginPollResponse {
        try await request(
            method: "POST",
            path: "/api/v1/auth/qr/poll",
            bodyDict: ["id": id, "secret": secret],
            auth: false
        )
    }

    func me() async throws -> UserProfile {
        try await request(path: "/api/v1/auth/me")
    }

    func updateMe(body: JSONPatch) async throws -> UserProfile {
        try await requestRawBody(method: "PATCH", path: "/api/v1/auth/me", bodyData: body.data)
    }

    func logout(refreshToken: String) async throws {
        try await requestVoid(
            method: "POST",
            path: "/api/v1/auth/logout",
            bodyDict: ["refreshToken": refreshToken],
            auth: false
        )
    }
}
