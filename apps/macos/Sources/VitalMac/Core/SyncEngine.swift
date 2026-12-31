import Foundation

/// Maintains a resilient WebSocket connection to `/api/v1/sync/events`:
/// - Sends `hello` auth frame
/// - Actively refreshes expired JWT on 4401 close code so background alerts stay alive beyond 15m TTL
/// - Runs client-side `sendPing` keepalive every 35s with 10s timeout to detect half-open connections
@MainActor
final class SyncSocketClient {
    enum ConnectionState: Equatable {
        case disconnected
        case connecting
        case connected
    }

    private(set) var state: ConnectionState = .disconnected
    var onStateChanged: ((ConnectionState) -> Void)?
    var onInvalidate: (() -> Void)?
    var onNotify: ((StickyAlertItem) -> Void)?

    private var origin: String?
    private var tokenProvider: (() -> String)?
    private var tokenRefresher: (() async -> String?)?
    private var session: URLSession?
    private var task: URLSessionWebSocketTask?
    private var reconnectTask: Task<Void, Never>?
    private var receiveTask: Task<Void, Never>?
    private var pingTask: Task<Void, Never>?
    private var attempt = 0
    private var stopped = true
    private var lastAuthRefreshAt: Date?

    func start(
        origin: String,
        tokenProvider: @escaping () -> String,
        tokenRefresher: (@escaping () async -> String?) = { nil }
    ) {
        stop()
        self.origin = origin
        self.tokenProvider = tokenProvider
        self.tokenRefresher = tokenRefresher
        self.stopped = false
        self.attempt = 0
        connect()
    }

    func stop() {
        stopped = true
        reconnectTask?.cancel()
        reconnectTask = nil
        receiveTask?.cancel()
        receiveTask = nil
        pingTask?.cancel()
        pingTask = nil
        task?.cancel(with: .goingAway, reason: nil)
        task = nil
        session?.invalidateAndCancel()
        session = nil
        setState(.disconnected)
    }

    func reconnectIfNeeded(force: Bool = false) {
        guard !stopped else { return }
        if force {
            teardownSocketOnly()
        }
        guard state == .disconnected else { return }
        reconnectTask?.cancel()
        reconnectTask = nil
        attempt = 0
        connect()
    }

    private func setState(_ next: ConnectionState) {
        guard state != next else { return }
        state = next
        onStateChanged?(next)
    }

    private func teardownSocketOnly() {
        receiveTask?.cancel()
        receiveTask = nil
        pingTask?.cancel()
        pingTask = nil
        task?.cancel(with: .goingAway, reason: nil)
        task = nil
        session?.invalidateAndCancel()
        session = nil
        setState(.disconnected)
    }

    private func connect() {
        guard !stopped, let origin, let tokenProvider else { return }
        let token = tokenProvider()
        guard !token.isEmpty, let wsURL = try? VitalProtocol.webSocketURL(origin: origin) else {
            return
        }
        setState(.connecting)

        let cfg = URLSessionConfiguration.default
        cfg.waitsForConnectivity = false
        let sess = URLSession(configuration: cfg)
        let ws = sess.webSocketTask(with: wsURL)
        self.session = sess
        self.task = ws
        ws.resume()

        let helloPayload = ["type": "hello", "token": token]
        if let data = try? JSONSerialization.data(withJSONObject: helloPayload),
           let text = String(data: data, encoding: .utf8) {
            ws.send(.string(text)) { [weak self] error in
                if error != nil {
                    Task { @MainActor in self?.handleDisconnect(closeCode: ws.closeCode.rawValue) }
                }
            }
        }

        receiveTask = Task { [weak self] in
            await self?.receiveLoop(ws: ws)
        }
    }

    private func startPingLoop(ws: URLSessionWebSocketTask) {
        pingTask?.cancel()
        pingTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 35_000_000_000)
                guard !Task.isCancelled, let self, self.task === ws, !self.stopped else { return }
                let alive = await self.sendPingWithTimeout(ws: ws, timeoutSeconds: 10)
                if !alive && self.task === ws {
                    self.handleDisconnect(closeCode: nil)
                    return
                }
            }
        }
    }

    private func sendPingWithTimeout(ws: URLSessionWebSocketTask, timeoutSeconds: Double) async -> Bool {
        await withCheckedContinuation { continuation in
            let lock = NSLock()
            var finished = false
            let finish: (Bool) -> Void = { ok in
                lock.lock()
                defer { lock.unlock() }
                guard !finished else { return }
                finished = true
                continuation.resume(returning: ok)
            }
            ws.sendPing { error in
                finish(error == nil)
            }
            DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + timeoutSeconds) {
                finish(false)
            }
        }
    }

    private func receiveLoop(ws: URLSessionWebSocketTask) async {
        while !Task.isCancelled && !stopped {
            do {
                let message = try await ws.receive()
                switch message {
                case .string(let text):
                    handleTextMessage(text, ws: ws)
                case .data(let data):
                    if let text = String(data: data, encoding: .utf8) {
                        handleTextMessage(text, ws: ws)
                    }
                @unknown default:
                    break
                }
            } catch {
                handleDisconnect(closeCode: ws.closeCode.rawValue)
                return
            }
        }
    }

    private func handleTextMessage(_ text: String, ws: URLSessionWebSocketTask) {
        guard let data = text.data(using: .utf8),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let type = json["type"] as? String else {
            return
        }
        switch type {
        case "ready":
            attempt = 0
            setState(.connected)
            startPingLoop(ws: ws)
        case "invalidate":
            onInvalidate?()
        case "notify":
            guard let id = json["id"] as? String, !id.isEmpty else { return }
            let title = (json["title"] as? String) ?? "Vital 提醒"
            let body = (json["body"] as? String) ?? ""
            let url = (json["url"] as? String) ?? "/today"
            onNotify?(StickyAlertItem(id: id, title: title, body: body, url: url))
        default:
            break
        }
    }

    private func handleDisconnect(closeCode: Int?) {
        let wasStopped = stopped
        teardownSocketOnly()
        guard !wasStopped else { return }

        // 4401 = server rejected expired/invalid JWT during `hello`. Refresh token proactively.
        if closeCode == 4401,
           let refresher = tokenRefresher,
           Date().timeIntervalSince(lastAuthRefreshAt ?? .distantPast) >= 15 {
            lastAuthRefreshAt = Date()
            reconnectTask?.cancel()
            reconnectTask = Task { [weak self] in
                guard let self else { return }
                let refreshed = await refresher()
                guard !Task.isCancelled, !self.stopped else { return }
                if refreshed != nil {
                    self.attempt = 0
                    self.connect()
                } else {
                    self.scheduleBackoffReconnect()
                }
            }
            return
        }

        scheduleBackoffReconnect()
    }

    private func scheduleBackoffReconnect() {
        attempt += 1
        let delaySeconds = min(60.0, pow(2.0, Double(min(attempt, 5))) + Double.random(in: 0.2...1.0))
        reconnectTask?.cancel()
        reconnectTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(delaySeconds * 1_000_000_000))
            guard !Task.isCancelled, let self, !self.stopped else { return }
            self.connect()
        }
    }
}
