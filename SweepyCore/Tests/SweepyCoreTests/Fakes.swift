import Foundation
@testable import SweepyCore

/// An in-memory Gmail: messages with labels, plus a simple history of inbox arrivals.
final class FakeMail: MailService {
    var messages: [String: MessageMeta] = [:]
    var arrivals: [(history: Int, id: String)] = []
    var history = 100
    var historyExpired = false
    var labelsByName: [String: String] = [:]
    var modifyCalls: [(ids: [String], add: [String], remove: [String])] = []
    var trashCalls: [String] = []
    var failNextModify = false

    /// A new email arrives in the inbox.
    func deliver(_ id: String, from: String, subject: String = "Hello", snippet: String = "Preview",
                 starred: Bool = false, date: Date = Date()) {
        var labels: Set<String> = [GmailLabel.inbox, GmailLabel.unread]
        if starred { labels.insert(GmailLabel.starred) }
        messages[id] = MessageMeta(id: id, threadId: "t-\(id)", labelIds: labels, fromHeader: from,
                                   subject: subject, snippet: snippet, internalDate: date)
        history += 1
        arrivals.append((history, id))
    }

    func ensureLabel(named name: String) async throws -> String {
        if let id = labelsByName[name] { return id }
        let id = "Label_\(labelsByName.count + 1)"
        labelsByName[name] = id
        return id
    }

    func currentHistoryId() async throws -> String { String(history) }

    func inboxAdditions(since historyId: String) async throws -> (ids: [String], historyId: String) {
        if historyExpired { throw MailError.historyExpired }
        let since = Int(historyId) ?? 0
        return (arrivals.filter { $0.history > since }.map(\.id), String(history))
    }

    func listMessageIDs(query: String?, labelIds: [String]) async throws -> [String] {
        messages.values.filter { meta in
            // Like Gmail: Trash is only searched when the query asks for it.
            let wantsTrash = query?.contains("in:trash") == true
            guard meta.labelIds.contains(GmailLabel.trash) == wantsTrash else { return false }
            guard labelIds.allSatisfy(meta.labelIds.contains) else { return false }
            guard let query else { return true }
            if query.contains("-in:inbox") && meta.labelIds.contains(GmailLabel.inbox) { return false }
            if query.contains("in:inbox") && !query.contains("-in:inbox") && !meta.labelIds.contains(GmailLabel.inbox) { return false }
            if query.contains("-is:starred") && meta.labelIds.contains(GmailLabel.starred) { return false }
            if let range = query.range(of: "from:(") {
                // Loose like Gmail's search: substring match. The cleaner must check strictly.
                let terms = query[range.upperBound...].dropLast().components(separatedBy: " OR ")
                return terms.contains { meta.fromHeader.lowercased().contains($0) }
            }
            return true
        }.map(\.id).sorted()
    }

    func metadata(id: String) async throws -> MessageMeta {
        guard let meta = messages[id] else { throw MailError.notFound }
        return meta
    }

    /// Runs once, right before the next label check (to simulate a change at the last moment).
    var beforeLabelsCheck: (() -> Void)?

    func labels(id: String) async throws -> Set<String>? {
        if let hook = beforeLabelsCheck {
            beforeLabelsCheck = nil
            hook()
        }
        return messages[id]?.labelIds
    }

    func modify(ids: [String], add: [String], remove: [String]) async throws {
        if failNextModify {
            failNextModify = false
            throw MailError.offline
        }
        modifyCalls.append((ids, add, remove))
        for id in ids {
            guard var meta = messages[id] else { throw MailError.notFound }
            meta.labelIds.formUnion(add)
            meta.labelIds.subtract(remove)
            messages[id] = meta
        }
    }

    func trash(id: String) async throws {
        guard var meta = messages[id] else { throw MailError.notFound }
        trashCalls.append(id)
        meta.labelIds.insert(GmailLabel.trash)
        meta.labelIds.remove(GmailLabel.inbox)
        messages[id] = meta
    }

    var untrashCalls: [String] = []

    func untrash(id: String) async throws {
        guard messages[id] != nil else { throw MailError.notFound }
        untrashCalls.append(id)
        messages[id]?.labelIds.remove(GmailLabel.trash)
    }

    /// A Gmail filter set to "straight to Trash" handles an arriving email.
    func deliverFilteredToTrash(_ id: String, from: String, label: String, date: Date = Date()) {
        messages[id] = MessageMeta(id: id, threadId: "t-\(id)", labelIds: [label, GmailLabel.trash],
                                   fromHeader: from, subject: "Offer", snippet: "Buy now", internalDate: date)
    }

    // What the user does in Gmail on their phone.
    func userEdit(_ id: String, add: [String] = [], remove: [String] = []) {
        messages[id]?.labelIds.formUnion(add)
        messages[id]?.labelIds.subtract(remove)
    }
}

@MainActor
final class MemoryStore: CatchStore {
    var recordsByID: [String: CaughtRecord] = [:]
    var rules: [BlockRule] = []
    var historyId: String?

    func record(_ messageId: String) -> CaughtRecord? { recordsByID[messageId] }
    func save(_ record: CaughtRecord) { recordsByID[record.messageId] = record }
    func deleteRecord(_ messageId: String) { recordsByID[messageId] = nil }
    func records(with status: CatchStatus) -> [CaughtRecord] {
        recordsByID.values.filter { $0.status == status }.sorted { $0.messageId < $1.messageId }
    }
}

/// A clock the tests move forward by hand.
final class TestClock {
    var now = Date(timeIntervalSince1970: 1_800_000_000)
    func advance(days: Double) { now = now.addingTimeInterval(days * 86_400) }
}
