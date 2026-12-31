import Foundation

/// Maintains a WebSocket connection to `/api/v1/sync/events`, sends `hello`,
/// and dispatches `invalidate` / `notify` messages to the main actor.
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
    private var session: URLSession?
    private var task: URLSessionWebSocketTask?
    private var reconnectTask: Task<Void, Never>?
    private var receiveTask: Task<Void, Never>?
    private var attempt = 0
    private var stopped = true

    func start(origin: String, tokenProvider: @escaping () -> String) {
        stop()
        self.origin = origin
        self.tokenProvider = tokenProvider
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
        task?.cancel(with: .goingAway, reason: nil)
        task = nil
        session?.invalidateAndCancel()
        session = nil
        setState(.disconnected)
    }

    func reconnectIfNeeded() {
        guard !stopped, state == .disconnected else { return }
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
                    Task { @MainActor in self?.handleDisconnect() }
                }
            }
        }

        receiveTask = Task { [weak self] in
            await self?.receiveLoop(ws: ws)
        }
    }

    private func receiveLoop(ws: URLSessionWebSocketTask) async {
        while !Task.isCancelled && !stopped {
            do {
                let message = try await ws.receive()
                switch message {
                case .string(let text):
                    handleTextMessage(text)
                case .data(let data):
                    if let text = String(data: data, encoding: .utf8) {
                        handleTextMessage(text)
                    }
                @unknown default:
                    break
                }
            } catch {
                handleDisconnect()
                return
            }
        }
    }

    private func handleTextMessage(_ text: String) {
        guard let data = text.data(using: .utf8),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let type = json["type"] as? String else {
            return
        }
        switch type {
        case "ready":
            attempt = 0
            setState(.connected)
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

    private func handleDisconnect() {
        receiveTask?.cancel()
        receiveTask = nil
        task?.cancel(with: .goingAway, reason: nil)
        task = nil
        session?.invalidateAndCancel()
        session = nil
        setState(.disconnected)
        guard !stopped else { return }

        attempt += 1
        let delaySeconds = min(60.0, pow(2.0, Double(min(attempt, 5))) + Double.random(in: 0.2...1.0))
        reconnectTask?.cancel()
        reconnectTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(delaySeconds * 1_000_000_000))
            guard !Task.isCancelled else { return }
            self?.connect()
        }
    }
}
