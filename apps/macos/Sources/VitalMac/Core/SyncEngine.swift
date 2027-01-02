import Foundation
import os

private final class SyncSocketDelegateProxy: NSObject, URLSessionWebSocketDelegate, @unchecked Sendable {
    private let onClose: (URLSessionWebSocketTask, Int) -> Void

    init(onClose: @escaping (URLSessionWebSocketTask, Int) -> Void) {
        self.onClose = onClose
        super.init()
    }

    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping (URLRequest?) -> Void
    ) {
        completionHandler(nil)
    }

    func urlSession(
        _ session: URLSession,
        webSocketTask: URLSessionWebSocketTask,
        didCloseWith closeCode: URLSessionWebSocketTask.CloseCode,
        reason: Data?
    ) {
        onClose(webSocketTask, closeCode.rawValue)
    }
}

private final class PingBoolWaiter: @unchecked Sendable {
    private enum State {
        case initial
        case waiting(CheckedContinuation<Bool, Never>)
        case earlyResult(Bool)
        case resumed
    }

    private let lock = NSLock()
    private var state: State = .initial
    private var timeoutItem: DispatchWorkItem?

    func setContinuation(_ continuation: CheckedContinuation<Bool, Never>) -> Bool {
        lock.lock()
        switch state {
        case .initial:
            state = .waiting(continuation)
            lock.unlock()
            return true
        case .earlyResult(let value):
            state = .resumed
            let item = timeoutItem
            timeoutItem = nil
            lock.unlock()
            item?.cancel()
            continuation.resume(returning: value)
            return false
        case .waiting, .resumed:
            lock.unlock()
            return false
        }
    }

    func scheduleTimeout(seconds: Double) {
        let item = DispatchWorkItem { [self] in
            self.resume(false)
        }
        lock.lock()
        switch state {
        case .initial, .waiting:
            timeoutItem = item
            lock.unlock()
            DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + seconds, execute: item)
        case .earlyResult, .resumed:
            lock.unlock()
        }
    }

    func resume(_ value: Bool) {
        lock.lock()
        let continuation: CheckedContinuation<Bool, Never>?
        let item = timeoutItem
        timeoutItem = nil
        switch state {
        case .initial:
            state = .earlyResult(value)
            continuation = nil
        case .waiting(let c):
            state = .resumed
            continuation = c
        case .earlyResult, .resumed:
            continuation = nil
        }
        lock.unlock()
        item?.cancel()
        continuation?.resume(returning: value)
    }
}

/// Maintains a resilient WebSocket connection to `/api/v1/sync/events`:
/// - Sends `hello` auth frame with 15s handshake timeout
/// - Captures close codes via `URLSessionWebSocketDelegate` and proactively refreshes expired JWT on `4401`
/// - Strictly guards every callback against stale sockets (`self.task === ws`) so teardowns never kill newer connections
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
    private var tokenRefresher: ((String) async -> String?)?
    private var delegateProxy: SyncSocketDelegateProxy?
    nonisolated(unsafe) private var session: URLSession?
    nonisolated(unsafe) private var task: URLSessionWebSocketTask?
    nonisolated(unsafe) private var reconnectTask: Task<Void, Never>?
    nonisolated(unsafe) private var receiveTask: Task<Void, Never>?
    nonisolated(unsafe) private var handshakeTask: Task<Void, Never>?
    nonisolated(unsafe) private var pingTask: Task<Void, Never>?
    nonisolated(unsafe) private var probeTask: Task<Void, Never>?
    private var attempt = 0
    private var stopped = true
    private var sleeping = false
    private var online = true
    private var lastAuthRefreshAt: Date?
    private var lastHelloToken: String = ""
    private var connectingRefreshProbed = false

    deinit {
        reconnectTask?.cancel()
        receiveTask?.cancel()
        handshakeTask?.cancel()
        pingTask?.cancel()
        probeTask?.cancel()
        task?.cancel(with: .goingAway, reason: nil)
        session?.invalidateAndCancel()
    }

    func start(
        origin: String,
        tokenProvider: @escaping () -> String,
        tokenRefresher: (@escaping (String) async -> String?) = { _ in nil }
    ) {
        stop()
        self.origin = origin
        self.tokenProvider = tokenProvider
        self.tokenRefresher = tokenRefresher
        self.stopped = false
        self.sleeping = false
        self.attempt = 0
        self.connectingRefreshProbed = false
        connect()
    }

    func stop() {
        stopped = true
        sleeping = false
        reconnectTask?.cancel()
        reconnectTask = nil
        teardownSocketOnly()
    }

    func pauseForSleep() {
        guard !stopped else { return }
        sleeping = true
        reconnectTask?.cancel()
        reconnectTask = nil
        teardownSocketOnly()
    }

    func resumeFromWake() {
        guard !stopped else { return }
        sleeping = false
        guard online else { return }
        reconnectIfNeeded(force: true)
    }

    func setOnline(_ isOnline: Bool, autoReconnect: Bool = true) {
        online = isOnline
        guard !stopped else { return }
        if !isOnline {
            reconnectTask?.cancel()
            reconnectTask = nil
            teardownSocketOnly()
        } else if autoReconnect && !sleeping {
            reconnectIfNeeded(force: false)
        }
    }

    /// Immediately probes the active WebSocket with a short 5s ping timeout (e.g. after network interface churn)
    /// so dead half-open sockets reconnect promptly instead of waiting up to 45s for the periodic keepalive.
    func probeConnectionNow() {
        guard !stopped, !sleeping, online, state == .connected, let ws = self.task else { return }
        probeTask?.cancel()
        probeTask = Task { [weak self] in
            guard let self else { return }
            let alive = await self.sendPingWithTimeout(ws: ws, timeoutSeconds: 5)
            guard !Task.isCancelled, self.task === ws else { return }
            self.probeTask = nil
            if !alive {
                self.handleDisconnect(ws: ws, closeCode: nil)
            }
        }
    }

    func reconnectIfNeeded(force: Bool = false) {
        guard !stopped, !sleeping, online else { return }
        if force {
            reconnectTask?.cancel()
            reconnectTask = nil
            teardownSocketOnly()
        } else if reconnectTask != nil {
            // Respect active exponential backoff or in-flight 4401 token refresh
            return
        }
        guard state == .disconnected else { return }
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
        handshakeTask?.cancel()
        handshakeTask = nil
        pingTask?.cancel()
        pingTask = nil
        probeTask?.cancel()
        probeTask = nil
        delegateProxy = nil
        task?.cancel(with: .goingAway, reason: nil)
        task = nil
        session?.invalidateAndCancel()
        session = nil
        setState(.disconnected)
    }

    private func connect() {
        guard !stopped, !sleeping, let origin, let tokenProvider else { return }
        let token = tokenProvider()
        guard !token.isEmpty, let wsURL = try? VitalProtocol.webSocketURL(origin: origin) else {
            return
        }
        teardownSocketOnly()
        setState(.connecting)

        let cfg = URLSessionConfiguration.ephemeral
        cfg.waitsForConnectivity = false
        cfg.urlCache = nil
        cfg.httpCookieStorage = nil
        cfg.httpShouldSetCookies = false
        cfg.urlCredentialStorage = nil
        let proxy = SyncSocketDelegateProxy { [weak self] closedTask, code in
            Task { @MainActor in
                self?.handleDisconnect(ws: closedTask, closeCode: code)
            }
        }
        let sess = URLSession(configuration: cfg, delegate: proxy, delegateQueue: nil)
        let ws = sess.webSocketTask(with: wsURL)
        self.delegateProxy = proxy
        self.session = sess
        self.task = ws
        self.lastHelloToken = token
        ws.resume()

        let helloPayload = ["type": "hello", "token": token]
        if let data = try? JSONSerialization.data(withJSONObject: helloPayload),
           let text = String(data: data, encoding: .utf8) {
            ws.send(.string(text)) { [weak self] error in
                if error != nil {
                    Task { @MainActor in
                        self?.handleDisconnect(ws: ws, closeCode: ws.closeCode.rawValue)
                    }
                }
            }
        }

        // Guard against hung handshakes where neither `ready` nor error arrives
        handshakeTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 15_000_000_000)
            guard !Task.isCancelled, let self, self.task === ws, self.state == .connecting else { return }
            self.handleDisconnect(ws: ws, closeCode: nil)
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
                guard !Task.isCancelled, let self, self.task === ws, !self.stopped, !self.sleeping else { return }
                let alive = await self.sendPingWithTimeout(ws: ws, timeoutSeconds: 10)
                if !alive && self.task === ws {
                    self.handleDisconnect(ws: ws, closeCode: nil)
                    return
                }
            }
        }
    }

    private func sendPingWithTimeout(ws: URLSessionWebSocketTask, timeoutSeconds: Double) async -> Bool {
        let waiter = PingBoolWaiter()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                guard waiter.setContinuation(continuation) else { return }
                ws.sendPing { error in
                    waiter.resume(error == nil)
                }
                waiter.scheduleTimeout(seconds: timeoutSeconds)
            }
        } onCancel: {
            waiter.resume(false)
        }
    }

    private func receiveLoop(ws: URLSessionWebSocketTask) async {
        while !Task.isCancelled && !stopped && !sleeping && self.task === ws {
            do {
                let message = try await ws.receive()
                guard self.task === ws else { return }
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
                // If receive() threw before URLSessionWebSocketDelegate delivered closeCode (e.g., 4401),
                // yield briefly so didCloseWith can report the real close code first.
                let code = ws.closeCode.rawValue
                if code == 0 {
                    try? await Task.sleep(nanoseconds: 120_000_000)
                }
                guard self.task === ws else { return }
                handleDisconnect(ws: ws, closeCode: ws.closeCode.rawValue)
                return
            }
        }
    }

    private func handleTextMessage(_ text: String, ws: URLSessionWebSocketTask) {
        guard self.task === ws else { return }
        guard let data = text.data(using: .utf8),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let type = json["type"] as? String else {
            return
        }
        switch type {
        case "ready":
            handshakeTask?.cancel()
            handshakeTask = nil
            attempt = 0
            connectingRefreshProbed = false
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

    private func handleDisconnect(ws: URLSessionWebSocketTask, closeCode: Int?) {
        // Ignore stale disconnect callbacks from already-replaced sockets!
        guard self.task === ws else { return }
        let wasConnecting = (state == .connecting)
        let shouldStop = stopped || sleeping || !online
        teardownSocketOnly()
        guard !shouldStop else { return }

        let failedToken = lastHelloToken
        // Explicit 4401: always try proactive refresh (15s cooldown).
        // Handshake close without 4401 (could be proxy/firewall 502): probe refresh at most once per
        // disconnect streak (60s cooldown) without resetting backoff attempt, avoiding a 15s refresh storm.
        let now = Date()
        let explicit4401 = (closeCode == 4401)
        let connectingProbe = wasConnecting && (closeCode == nil || closeCode == 0) && !connectingRefreshProbed
        let cooldownOk = explicit4401
            ? now.timeIntervalSince(lastAuthRefreshAt ?? .distantPast) >= 15
            : now.timeIntervalSince(lastAuthRefreshAt ?? .distantPast) >= 60

        if (explicit4401 || connectingProbe),
           let refresher = tokenRefresher,
           cooldownOk {
            lastAuthRefreshAt = now
            if !explicit4401 {
                connectingRefreshProbed = true
            }
            reconnectTask?.cancel()
            reconnectTask = Task { [weak self] in
                guard let self else { return }
                let refreshed = await refresher(failedToken)
                guard !Task.isCancelled, !self.stopped, !self.sleeping, self.online else { return }
                if let refreshed, !refreshed.isEmpty, (explicit4401 || refreshed != failedToken) {
                    self.reconnectTask = nil
                    if explicit4401 {
                        self.attempt = 0
                    }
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
        guard !stopped, !sleeping, online else { return }
        attempt += 1
        let delaySeconds = min(60.0, pow(2.0, Double(min(attempt, 6))) + Double.random(in: 0.2...1.0))
        reconnectTask?.cancel()
        reconnectTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(delaySeconds * 1_000_000_000))
            guard !Task.isCancelled, let self, !self.stopped, !self.sleeping, self.online else { return }
            self.reconnectTask = nil
            self.connect()
        }
    }
}
