import AppKit
import CryptoKit
import Foundation

enum AuthError: LocalizedError {
    case notConfigured
    case cancelled
    case timedOut
    case stateMismatch
    case denied(String)
    case tokenRequestFailed(String)
    case signInExpired

    var errorDescription: String? {
        switch self {
        case .notConfigured: return "This copy of Sweepy is missing its Google sign-in setup. Please install Sweepy again."
        case .cancelled: return "Sign-in was cancelled."
        case .timedOut: return "Sign-in took too long. Please try again."
        case .stateMismatch: return "The sign-in reply did not match this request. Please try again."
        case .denied(let reason): return "Google did not allow access (\(reason))."
        case .tokenRequestFailed(let reason): return "Could not finish sign-in: \(reason)"
        case .signInExpired: return "Your Google sign-in expired. Please sign in again."
        }
    }
}

struct OAuthConfig {
    static let modifyScope = "https://www.googleapis.com/auth/gmail.modify"
    /// Lets Sweepy add and remove Gmail filters for blocked senders.
    static let filtersScope = "https://www.googleapis.com/auth/gmail.settings.basic"
    static let scope = "\(modifyScope) \(filtersScope)"
    static let authURL = URL(string: "https://accounts.google.com/o/oauth2/v2/auth")!
    static let tokenURL = URL(string: "https://oauth2.googleapis.com/token")!
    static let revokeURL = URL(string: "https://oauth2.googleapis.com/revoke")!

    let clientID: String
    let clientSecret: String?

    /// Reads the values that the build copied from Config/Secrets.xcconfig into Info.plist.
    static func fromBundle() -> OAuthConfig? {
        func value(_ key: String) -> String? {
            guard let text = Bundle.main.object(forInfoDictionaryKey: key) as? String else { return nil }
            let trimmed = text.trimmingCharacters(in: .whitespaces)
            return trimmed.isEmpty || trimmed.contains("$(") ? nil : trimmed
        }
        guard let id = value("GoogleClientID"), id.hasSuffix(".apps.googleusercontent.com") else { return nil }
        return OAuthConfig(clientID: id, clientSecret: value("GoogleClientSecret"))
    }
}

struct Tokens: Codable {
    var accessToken: String
    var refreshToken: String
    var expiresAt: Date
    /// The permissions Google granted (space-separated). nil for sign-ins from older versions.
    var scopes: String?
}

/// Google sign-in in the system browser with PKCE; tokens are kept in the Keychain only.
@MainActor
final class GoogleAuth: ObservableObject {
    @Published private(set) var isSignedIn: Bool
    private let config: OAuthConfig?
    private var tokens: Tokens?
    private var refreshTask: Task<Tokens, Error>?
    private var server: LoopbackServer?
    /// Where this account's tokens live in the Keychain; each Gmail account has its own entry.
    private let keychainAccount: String

    var isConfigured: Bool { config != nil }

    /// True if you allowed Sweepy to manage Gmail filters when signing in.
    var canManageFilters: Bool { tokens?.scopes?.contains(OAuthConfig.filtersScope) == true }

    init(keychainAccount: String) {
        self.keychainAccount = keychainAccount
        config = OAuthConfig.fromBundle()
        tokens = Keychain.load(account: keychainAccount).flatMap { try? JSONDecoder().decode(Tokens.self, from: $0) }
        isSignedIn = tokens != nil
    }

    // MARK: Sign in

    func signIn() async throws {
        guard let config else { throw AuthError.notConfigured }
        server?.stop()
        let server = LoopbackServer()
        self.server = server
        defer { server.stop() }

        let port = try await server.start()
        let redirectURI = "http://127.0.0.1:\(port)"
        let verifier = Self.randomURLSafe(bytes: 32)
        let challenge = Self.base64URL(Data(SHA256.hash(data: Data(verifier.utf8))))
        let state = Self.randomURLSafe(bytes: 16)

        var components = URLComponents(url: OAuthConfig.authURL, resolvingAgainstBaseURL: false)!
        components.queryItems = [
            URLQueryItem(name: "client_id", value: config.clientID),
            URLQueryItem(name: "redirect_uri", value: redirectURI),
            URLQueryItem(name: "response_type", value: "code"),
            URLQueryItem(name: "scope", value: OAuthConfig.scope),
            URLQueryItem(name: "code_challenge", value: challenge),
            URLQueryItem(name: "code_challenge_method", value: "S256"),
            URLQueryItem(name: "state", value: state),
            URLQueryItem(name: "access_type", value: "offline"),
            // Always show Google's account chooser, so you can pick which Gmail account to add.
            URLQueryItem(name: "prompt", value: "select_account consent"),
        ]
        NSWorkspace.shared.open(components.url!)

        let reply = try await server.waitForCallback()
        let items = Dictionary(reply.queryItems?.map { ($0.name, $0.value ?? "") } ?? [], uniquingKeysWith: { a, _ in a })
        NSApp.activate(ignoringOtherApps: true)
        if let error = items["error"] { throw AuthError.denied(error) }
        guard items["state"] == state else { throw AuthError.stateMismatch }
        guard let code = items["code"] else { throw AuthError.tokenRequestFailed("no code") }

        var form = [
            "code": code,
            "client_id": config.clientID,
            "code_verifier": verifier,
            "redirect_uri": redirectURI,
            "grant_type": "authorization_code",
        ]
        if let secret = config.clientSecret { form["client_secret"] = secret }
        let response = try await Self.postForm(OAuthConfig.tokenURL, form)
        guard let refresh = response.refresh_token else {
            throw AuthError.tokenRequestFailed("Google sent no refresh token")
        }
        try store(Tokens(accessToken: response.access_token, refreshToken: refresh,
                         expiresAt: Date().addingTimeInterval(TimeInterval(response.expires_in ?? 3600)),
                         scopes: response.scope))
    }

    func cancelSignIn() {
        server?.stop()
    }

    func signOut() async {
        if let token = tokens?.refreshToken {
            _ = try? await Self.postForm(OAuthConfig.revokeURL, ["token": token], expectJSON: false)
        }
        clear()
    }

    /// Forgets the tokens (after they stopped working).
    func clear() {
        tokens = nil
        refreshTask?.cancel()
        refreshTask = nil
        Keychain.delete(account: keychainAccount)
        isSignedIn = false
    }

    // MARK: Access tokens

    /// A valid access token, refreshed when it is about to expire.
    func accessToken(forceRefresh: Bool = false) async throws -> String {
        guard let current = tokens else { throw AuthError.signInExpired }
        if !forceRefresh && current.expiresAt > Date().addingTimeInterval(60) {
            return current.accessToken
        }
        if let refreshTask { return try await refreshTask.value.accessToken }
        let task = Task { () throws -> Tokens in
            try await self.refresh(current)
        }
        refreshTask = task
        defer { refreshTask = nil }
        return try await task.value.accessToken
    }

    private func refresh(_ current: Tokens) async throws -> Tokens {
        guard let config else { throw AuthError.notConfigured }
        var form = [
            "client_id": config.clientID,
            "refresh_token": current.refreshToken,
            "grant_type": "refresh_token",
        ]
        if let secret = config.clientSecret { form["client_secret"] = secret }
        do {
            let response = try await Self.postForm(OAuthConfig.tokenURL, form)
            let updated = Tokens(accessToken: response.access_token,
                                 refreshToken: response.refresh_token ?? current.refreshToken,
                                 expiresAt: Date().addingTimeInterval(TimeInterval(response.expires_in ?? 3600)),
                                 scopes: response.scope ?? current.scopes)
            try store(updated)
            return updated
        } catch AuthError.tokenRequestFailed(let reason) where reason.contains("invalid_grant") {
            // Revoked, expired (Testing mode: 7 days), or password changed.
            clear()
            throw AuthError.signInExpired
        }
    }

    private func store(_ new: Tokens) throws {
        try Keychain.save(JSONEncoder().encode(new), account: keychainAccount)
        tokens = new
        isSignedIn = true
    }

    // MARK: Helpers

    private struct TokenResponse: Decodable {
        var access_token: String
        var refresh_token: String?
        var expires_in: Int?
        var scope: String?
    }

    private static func postForm(_ url: URL, _ form: [String: String], expectJSON: Bool = true) async throws -> TokenResponse {
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~")
        request.httpBody = form.map { key, value in
            "\(key)=\(value.addingPercentEncoding(withAllowedCharacters: allowed) ?? "")"
        }.joined(separator: "&").data(using: .utf8)

        let (data, response) = try await GmailAPI.session.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(status) else {
            let text = String(data: data, encoding: .utf8) ?? "HTTP \(status)"
            throw AuthError.tokenRequestFailed(text)
        }
        if !expectJSON { return TokenResponse(access_token: "") }
        return try JSONDecoder().decode(TokenResponse.self, from: data)
    }

    nonisolated private static func randomURLSafe(bytes: Int) -> String {
        var data = Data(count: bytes)
        _ = data.withUnsafeMutableBytes { SecRandomCopyBytes(kSecRandomDefault, bytes, $0.baseAddress!) }
        return base64URL(data)
    }

    nonisolated static func base64URL(_ data: Data) -> String {
        data.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }
}
