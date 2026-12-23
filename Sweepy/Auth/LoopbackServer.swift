import Foundation
import Network

/// A tiny one-shot web server on 127.0.0.1. Google's sign-in page sends the browser back to it
/// with the authorization code. It only accepts connections from this Mac.
final class LoopbackServer {
    private var listener: NWListener?
    private let queue = DispatchQueue(label: "Sweepy.LoopbackServer")
    private var callback: CheckedContinuation<URLComponents, Error>?
    private var result: Result<URLComponents, Error>?

    /// Starts listening on a free port and returns it.
    func start() async throws -> UInt16 {
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
        parameters.acceptLocalOnly = true
        let listener = try NWListener(using: parameters)
        self.listener = listener
        listener.newConnectionHandler = { [weak self] connection in self?.handle(connection) }

        return try await withCheckedThrowingContinuation { continuation in
            var resumed = false
            listener.stateUpdateHandler = { state in
                guard !resumed else { return }
                switch state {
                case .ready:
                    resumed = true
                    continuation.resume(returning: listener.port?.rawValue ?? 0)
                case .failed(let error):
                    resumed = true
                    continuation.resume(throwing: error)
                default:
                    break
                }
            }
            listener.start(queue: queue)
        }
    }

    /// Waits until the browser comes back with ?code=... (or ?error=...).
    func waitForCallback(timeout: TimeInterval = 300) async throws -> URLComponents {
        let timer = Task { [weak self] in
            try await Task.sleep(nanoseconds: UInt64(timeout * 1_000_000_000))
            self?.finish(.failure(AuthError.timedOut))
        }
        defer { timer.cancel() }
        return try await withCheckedThrowingContinuation { continuation in
            queue.async {
                if let early = self.result {
                    continuation.resume(with: early)
                } else {
                    self.callback = continuation
                }
            }
        }
    }

    func stop() {
        finish(.failure(AuthError.cancelled))
        queue.async {
            self.listener?.cancel()
            self.listener = nil
        }
    }

    /// Delivers the outcome once; later calls are ignored.
    private func finish(_ outcome: Result<URLComponents, Error>) {
        queue.async {
            guard self.result == nil else { return }
            self.result = outcome
            self.callback?.resume(with: outcome)
            self.callback = nil
        }
    }

    private func handle(_ connection: NWConnection) {
        connection.start(queue: queue)
        connection.receive(minimumIncompleteLength: 1, maximumLength: 64 * 1024) { [weak self] data, _, _, _ in
            guard let self else { return }
            let request = data.flatMap { String(data: $0, encoding: .utf8) } ?? ""
            // First line: GET /?code=...&state=... HTTP/1.1
            let target = request.split(separator: "\r\n").first?.split(separator: " ").dropFirst().first ?? ""
            let components = URLComponents(string: "http://127.0.0.1" + target)
            let items = components?.queryItems ?? []
            let isCallback = items.contains { $0.name == "code" || $0.name == "error" }

            let body = isCallback
                ? "<html><body style=\"font-family:-apple-system;padding:40px\"><h2>Sweepy</h2><p>Sign-in finished. You can close this tab and go back to Sweepy.</p></body></html>"
                : "Not found"
            let status = isCallback ? "200 OK" : "404 Not Found"
            let response = "HTTP/1.1 \(status)\r\nContent-Type: text/html; charset=utf-8\r\nContent-Length: \(body.utf8.count)\r\nConnection: close\r\n\r\n\(body)"
            connection.send(content: response.data(using: .utf8), completion: .contentProcessed { _ in
                connection.cancel()
            })

            if isCallback, let components {
                self.finish(.success(components))
            }
        }
    }
}
