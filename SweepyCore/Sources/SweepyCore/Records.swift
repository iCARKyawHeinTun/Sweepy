import Foundation

/// The state of one caught email. Stored per Gmail message ID, so an email is never caught twice.
public enum CatchStatus: String, Codable, Sendable, CaseIterable {
    /// Saved locally, Gmail change not yet confirmed (retried on the next check).
    case pending
    /// In "Deleting soon", the 7 days are running.
    case waiting
    /// Taken back by the user; never caught again.
    case rescued
    /// Moved to Trash (or already gone from Gmail).
    case deleted
    /// Dry run: would have been caught, nothing changed in Gmail.
    case preview

    /// Text for the log's Status column.
    public var title: String {
        switch self {
        case .pending, .waiting: return "Waiting"
        case .rescued: return "Rescued"
        case .deleted: return "Deleted"
        case .preview: return "Preview"
        }
    }
}

public struct CaughtRecord: Equatable, Sendable, Identifiable {
    public var id: String { messageId }
    public var messageId: String
    public var threadId: String
    public var fromAddress: String
    public var fromName: String
    public var subject: String
    public var gist: String
    public var receivedAt: Date
    public var caughtAt: Date
    /// When the email entered "Deleting soon"; the 7 days count from here.
    public var enteredAt: Date
    public var ruleID: UUID?
    public var ruleText: String
    public var status: CatchStatus
    public var statusChangedAt: Date

    public init(messageId: String, threadId: String, fromAddress: String, fromName: String,
                subject: String, gist: String, receivedAt: Date, caughtAt: Date, enteredAt: Date,
                ruleID: UUID?, ruleText: String, status: CatchStatus, statusChangedAt: Date) {
        self.messageId = messageId
        self.threadId = threadId
        self.fromAddress = fromAddress
        self.fromName = fromName
        self.subject = subject
        self.gist = gist
        self.receivedAt = receivedAt
        self.caughtAt = caughtAt
        self.enteredAt = enteredAt
        self.ruleID = ruleID
        self.ruleText = ruleText
        self.status = status
        self.statusChangedAt = statusChangedAt
    }
}

/// Where caught emails, rules and the Gmail sync position are kept (SwiftData in the app).
@MainActor
public protocol CatchStore: AnyObject {
    func record(_ messageId: String) -> CaughtRecord?
    func save(_ record: CaughtRecord)
    func deleteRecord(_ messageId: String)
    func records(with status: CatchStatus) -> [CaughtRecord]
    var rules: [BlockRule] { get }
    /// Gmail's change counter after the last successful check.
    var historyId: String? { get set }
}

// MARK: - The 7-day timer

public struct HoldTimer: Sendable {
    public var holdDays: Int

    public init(holdDays: Int = 7) {
        self.holdDays = holdDays
    }

    public func deadline(enteredAt: Date) -> Date {
        enteredAt.addingTimeInterval(TimeInterval(holdDays) * 86_400)
    }

    public func isDue(enteredAt: Date, now: Date) -> Bool {
        now >= deadline(enteredAt: enteredAt)
    }

    /// Whole days left, rounded up: 7 right after catching, 1 on the last day, 0 when due.
    public func daysLeft(enteredAt: Date, now: Date) -> Int {
        let remaining = deadline(enteredAt: enteredAt).timeIntervalSince(now)
        if remaining <= 0 { return 0 }
        return Int((remaining / 86_400).rounded(.up))
    }
}

// MARK: - Rescue check

public enum WaitingVerdict: Equatable, Sendable {
    /// Still in "Deleting soon": keep waiting (or trash when due).
    case keep
    /// The user took it back (label removed, starred, or back in the inbox).
    case rescue
    /// Already in Trash or gone from Gmail.
    case gone
}

public enum RescueCheck {
    /// Decides from the email's current Gmail labels. `labels == nil` means Gmail no longer has it.
    public static func verdict(labels: Set<String>?, deletingSoonLabelID: String) -> WaitingVerdict {
        guard let labels else { return .gone }
        if labels.contains(GmailLabel.trash) { return .gone }
        if !labels.contains(deletingSoonLabelID)
            || labels.contains(GmailLabel.starred)
            || labels.contains(GmailLabel.inbox) {
            return .rescue
        }
        return .keep
    }
}

public enum GmailLabel {
    public static let inbox = "INBOX"
    public static let starred = "STARRED"
    public static let trash = "TRASH"
    public static let unread = "UNREAD"
    public static let sent = "SENT"
    public static let deletingSoonName = "Deleting soon"
}
