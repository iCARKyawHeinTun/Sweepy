import Foundation
import SweepyCore

/// Talks to https://gmail.googleapis.com only. Retries rate limits and short outages with
/// growing pauses; only safe (repeatable) requests are retried.
@MainActor
final class GmailAPI {
    /// No disk cache and no cookies: mail content stays out of caches.
    nonisolated static let session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.urlCache = nil
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.timeoutIntervalForRequest = 30
        config.waitsForConnectivity = false
        return URLSession(configuration: config)
    }()

    private let base = URL(string: "https://gmail.googleapis.com/gmail/v1/users/me/")!
    private let auth: GoogleAuth
    private let maxAttempts = 6

    init(auth: GoogleAuth) {
        self.auth = auth
    }

    enum Method: String { case get = "GET", post = "POST", put = "PUT", delete = "DELETE" }

    /// Sends a request and decodes the JSON reply.
    /// `repeatable: false` (sending an email) never retries after the request may have arrived.
    func call<T: Decodable>(_ method: Method, _ path: String, query: [URLQueryItem] = [],
                            body: (any Encodable)? = nil, repeatable: Bool = true,
                            as type: T.Type = T.self) async throws -> T {
        var components = URLComponents(url: base.appendingPathComponent(path), resolvingAgainstBaseURL: false)!
        if !query.isEmpty { components.queryItems = query }
        var request = URLRequest(url: components.url!)
        request.httpMethod = method.rawValue
        if let body {
            request.httpBody = try JSONEncoder().encode(body)
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }

        var refreshed = false
        var attempt = 0
        while true {
            attempt += 1
            await pace(cost: Self.cost(method, path))
            let token: String
            do {
                token = try await auth.accessToken()
            } catch AuthError.signInExpired {
                throw MailError.signInExpired
            } catch let error as URLError {
                throw Self.isOffline(error) ? MailError.offline : error
            }
            request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")

            let data: Data
            let response: URLResponse
            do {
                await acquire()
                defer { release() }
                (data, response) = try await Self.session.data(for: request)
            } catch let error as URLError {
                if Self.isOffline(error) {
                    // The request may not have reached Google; still, never resend an email.
                    if repeatable && attempt < 3 {
                        try await pause(attempt: attempt, retryAfter: nil)
                        continue
                    }
                    throw MailError.offline
                }
                throw error
            }
            let http = response as? HTTPURLResponse
            let status = http?.statusCode ?? 0

            if (200..<300).contains(status) {
                if data.isEmpty { return try JSONDecoder().decode(T.self, from: Data("{}".utf8)) }
                return try JSONDecoder().decode(T.self, from: data)
            }

            let envelope = try? JSONDecoder().decode(GErrorEnvelope.self, from: data)
            let reasons = Set(envelope?.error.errors?.compactMap(\.reason) ?? [])
            let message = envelope?.error.message ?? String(data: data, encoding: .utf8) ?? ""

            switch status {
            case 401 where !refreshed:
                // Access token expired early: refresh once and try again.
                refreshed = true
                do { _ = try await auth.accessToken(forceRefresh: true) } catch AuthError.signInExpired {
                    throw MailError.signInExpired
                }
                continue
            case 401:
                auth.clear()
                throw MailError.signInExpired
            case 404:
                throw MailError.notFound
            case _ where status == 429
                || (status == 403 && (reasons.contains("rateLimitExceeded") || reasons.contains("userRateLimitExceeded"))):
                // Gmail is asking us to slow down. Retrying is safe: Google rejected the request.
                NSLog("Sweepy: Gmail asked to slow down (status \(status), \(reasons.sorted().joined(separator: ",")), attempt \(attempt))")
                guard attempt < maxAttempts else { throw MailError.rateLimited }
                let retryAfter = http?.value(forHTTPHeaderField: "Retry-After").flatMap(Double.init)
                try await pause(attempt: attempt, retryAfter: retryAfter)
                continue
            case 500, 502, 503, 504:
                guard repeatable, attempt < maxAttempts else { throw MailError.http(status, message) }
                try await pause(attempt: attempt, retryAfter: nil)
                continue
            default:
                throw MailError.http(status, message)
            }
        }
    }

    // MARK: Pacing

    /// Gmail also limits how many requests may be open at once for one account,
    /// so at most this many are sent at the same time; the rest wait their turn.
    private let maxOpen = 5
    private var open = 0
    private var queue: [CheckedContinuation<Void, Never>] = []

    private func acquire() async {
        if open < maxOpen {
            open += 1
            return
        }
        await withCheckedContinuation { queue.append($0) } // the slot is handed over in release()
    }

    private func release() {
        if queue.isEmpty { open -= 1 } else { queue.removeFirst().resume() }
    }

    /// Gmail allows each app about 250 "quota units" per second for one account; every kind
    /// of request costs some units. Sweepy spends at most `unitsPerSecond`, a little under the
    /// limit, so Gmail never has to ask it to slow down. Up to `burst` units can go at once.
    private let unitsPerSecond = 200.0
    private let burst = 250.0
    private lazy var budget = burst
    private var refilledAt = Date()

    private func pace(cost: Double) async {
        while true {
            let now = Date()
            budget = min(burst, budget + now.timeIntervalSince(refilledAt) * unitsPerSecond)
            refilledAt = now
            if budget >= cost {
                budget -= cost
                return
            }
            let wait = (cost - budget) / unitsPerSecond
            try? await Task.sleep(nanoseconds: UInt64(wait * 1_000_000_000))
        }
    }

    /// Roughly what Gmail charges for a request (from Google's published quota table).
    nonisolated static func cost(_ method: Method, _ path: String) -> Double {
        let parts = path.split(separator: "/")
        switch (method, parts.first ?? "") {
        case (.post, "messages") where path.hasSuffix("send"): return 100
        case (.post, "drafts") where path.hasSuffix("send"): return 100
        case (.post, "messages") where path.hasSuffix("batchModify"): return 50
        case (_, "threads") where parts.count == 1: return 10   // list
        case (_, "threads"): return 10                          // get or modify a conversation
        case (_, "history"): return 2
        case (_, "labels"), (_, "profile"): return 1
        case (_, "settings"): return 5
        case (_, "drafts"): return 10
        default: return 5                                       // messages: list, get, modify, trash
        }
    }

    /// Waits 1, 2, 4, 8, 16 ... seconds (plus a little randomness), or what Gmail asked for.
    private func pause(attempt: Int, retryAfter: Double?) async throws {
        let seconds = min(retryAfter ?? pow(2, Double(attempt - 1)) + Double.random(in: 0...1), 64)
        try await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
    }

    private static func isOffline(_ error: URLError) -> Bool {
        [.notConnectedToInternet, .networkConnectionLost, .timedOut, .cannotFindHost,
         .cannotConnectToHost, .dnsLookupFailed, .dataNotAllowed, .internationalRoamingOff]
            .contains(error.code)
    }
}
