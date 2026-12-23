import Foundation

public enum MailError: Error, Equatable, Sendable {
    case notFound
    /// The saved Gmail history position is too old; a full scan is needed.
    case historyExpired
    /// Sign-in expired or was revoked; the user must sign in again.
    case signInExpired
    case notSignedIn
    case offline
    /// Gmail asked us to slow down and retries ran out.
    case rateLimited
    case http(Int, String)
    case invalidResponse
}

/// One email's headers and labels (no body).
public struct MessageMeta: Equatable, Sendable {
    public var id: String
    public var threadId: String
    public var labelIds: Set<String>
    public var fromHeader: String
    public var subject: String
    public var snippet: String
    public var internalDate: Date

    public init(id: String, threadId: String, labelIds: Set<String>, fromHeader: String,
                subject: String, snippet: String, internalDate: Date) {
        self.id = id
        self.threadId = threadId
        self.labelIds = labelIds
        self.fromHeader = fromHeader
        self.subject = subject
        self.snippet = snippet
        self.internalDate = internalDate
    }
}

/// The Gmail calls the cleaner needs. The app talks to the Gmail REST API; tests use a fake.
public protocol MailService: AnyObject {
    /// Returns the ID of the label with this name, creating it if missing.
    func ensureLabel(named name: String) async throws -> String
    /// Gmail's current change counter.
    func currentHistoryId() async throws -> String
    /// IDs of messages added to the inbox since `historyId`. Throws `.historyExpired` if too old.
    func inboxAdditions(since historyId: String) async throws -> (ids: [String], historyId: String)
    /// All message IDs matching a search and/or labels (every page).
    func listMessageIDs(query: String?, labelIds: [String]) async throws -> [String]
    /// Headers and labels of one message. Throws `.notFound` if it no longer exists.
    func metadata(id: String) async throws -> MessageMeta
    /// Current labels of one message, or nil if Gmail no longer has it.
    func labels(id: String) async throws -> Set<String>?
    /// Adds and removes labels on single messages (never whole threads).
    func modify(ids: [String], add: [String], remove: [String]) async throws
    /// Moves one message to Trash. Never deletes permanently.
    func trash(id: String) async throws
    /// Takes one message out of Trash.
    func untrash(id: String) async throws
}

public enum GmailQuery {
    /// Gmail searches that find inbox emails possibly matching the rules. Only a pre-filter:
    /// every result is checked again with `SenderMatcher`.
    public static func inboxSearches(for rules: [BlockRule], chunkSize: Int = 25) -> [String] {
        let values = rules.map(\.value).sorted()
        return stride(from: 0, to: values.count, by: chunkSize).map { start in
            let chunk = values[start..<min(start + chunkSize, values.count)]
            return "in:inbox -is:starred from:(\(chunk.joined(separator: " OR ")))"
        }
    }
}
