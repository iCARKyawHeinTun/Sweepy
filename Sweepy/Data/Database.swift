import Foundation
import SwiftData
import SweepyCore

// Everything Sweepy remembers lives in one local SwiftData database inside the app's
// sandbox folder (~/Library/Containers/local.sweepy.Sweepy). Tokens are in the Keychain instead.

@Model
final class RuleEntity {
    /// "address:news@shop.com" or "domain:shop.com", so the same rule cannot be added twice.
    @Attribute(.unique) var key: String
    var ruleID: UUID
    var kindRaw: String
    var value: String
    var createdAt: Date

    init(rule: BlockRule) {
        key = "\(rule.kind.rawValue):\(rule.value)"
        ruleID = rule.id
        kindRaw = rule.kind.rawValue
        value = rule.value
        createdAt = rule.createdAt
    }

    var rule: BlockRule {
        BlockRule(id: ruleID, kind: RuleKind(rawValue: kindRaw) ?? .address, value: value, createdAt: createdAt)
    }
}

@Model
final class CaughtEntity {
    @Attribute(.unique) var messageId: String
    var threadId: String
    var fromAddress: String
    var fromName: String
    var subject: String
    var gist: String
    var receivedAt: Date
    var caughtAt: Date
    var enteredAt: Date
    var ruleID: UUID?
    var ruleText: String
    var statusRaw: String
    var statusChangedAt: Date

    init(_ r: CaughtRecord) {
        messageId = r.messageId
        threadId = r.threadId
        fromAddress = r.fromAddress
        fromName = r.fromName
        subject = r.subject
        gist = r.gist
        receivedAt = r.receivedAt
        caughtAt = r.caughtAt
        enteredAt = r.enteredAt
        ruleID = r.ruleID
        ruleText = r.ruleText
        statusRaw = r.status.rawValue
        statusChangedAt = r.statusChangedAt
    }

    func update(from r: CaughtRecord) {
        threadId = r.threadId
        fromAddress = r.fromAddress
        fromName = r.fromName
        subject = r.subject
        gist = r.gist
        receivedAt = r.receivedAt
        caughtAt = r.caughtAt
        enteredAt = r.enteredAt
        ruleID = r.ruleID
        ruleText = r.ruleText
        statusRaw = r.status.rawValue
        statusChangedAt = r.statusChangedAt
    }

    var status: CatchStatus { CatchStatus(rawValue: statusRaw) ?? .waiting }

    /// Shown in "Deleting soon": waiting, being caught, or previewed in dry run.
    var isWaiting: Bool { status == .waiting || status == .pending || status == .preview }

    var record: CaughtRecord {
        CaughtRecord(messageId: messageId, threadId: threadId, fromAddress: fromAddress, fromName: fromName,
                     subject: subject, gist: gist, receivedAt: receivedAt, caughtAt: caughtAt,
                     enteredAt: enteredAt, ruleID: ruleID, ruleText: ruleText, status: status,
                     statusChangedAt: statusChangedAt)
    }

    var senderText: String { fromName.isEmpty ? fromAddress : "\(fromName) <\(fromAddress)>" }
}

@Model
final class SettingsEntity {
    /// On at first launch: show what would be caught without changing Gmail.
    var dryRun: Bool = true
    var paused: Bool = false
    var historyId: String?
    var accountEmail: String?
    /// Load external images in every email without asking.
    var alwaysLoadImages: Bool = false
    /// How many days caught emails wait in "Deleting soon" before moving to Trash.
    var holdDays: Int = 7
    /// Gmail filters send blocked mail straight to Trash instead of "Deleting soon".
    var filtersTrash: Bool = false
    /// Senders (lowercased addresses) whose images always load.
    var trustedImageSenders: [String] = []

    init() {}
}

/// The `CatchStore` the cleaner uses, backed by SwiftData on the main thread.
@MainActor
final class SwiftDataStore: CatchStore {
    let container: ModelContainer
    var context: ModelContext { container.mainContext }
    let settings: SettingsEntity

    /// `url` nil: the original database file (the first account). Other accounts get their own file.
    init(url: URL? = nil, inMemory: Bool = false) throws {
        let configuration: ModelConfiguration
        if inMemory {
            configuration = ModelConfiguration(isStoredInMemoryOnly: true)
        } else if let url {
            configuration = ModelConfiguration(url: url)
        } else {
            configuration = ModelConfiguration()
        }
        container = try ModelContainer(for: RuleEntity.self, CaughtEntity.self, SettingsEntity.self,
                                       configurations: configuration)
        let context = container.mainContext
        if let existing = try context.fetch(FetchDescriptor<SettingsEntity>()).first {
            settings = existing
        } else {
            settings = SettingsEntity()
            context.insert(settings)
            try context.save()
        }
    }

    /// Deletes everything in this database (when its account is removed from Sweepy).
    func eraseAll() {
        try? context.delete(model: RuleEntity.self)
        try? context.delete(model: CaughtEntity.self)
        settings.historyId = nil
        settings.accountEmail = nil
        settings.trustedImageSenders = []
        persist()
    }

    func persist() {
        do { try context.save() } catch { NSLog("Sweepy: could not save: \(error)") }
    }

    // MARK: CatchStore

    func record(_ messageId: String) -> CaughtRecord? {
        entity(messageId)?.record
    }

    func entity(_ messageId: String) -> CaughtEntity? {
        var descriptor = FetchDescriptor<CaughtEntity>(predicate: #Predicate { $0.messageId == messageId })
        descriptor.fetchLimit = 1
        return try? context.fetch(descriptor).first
    }

    func save(_ record: CaughtRecord) {
        if let existing = entity(record.messageId) {
            existing.update(from: record)
        } else {
            context.insert(CaughtEntity(record))
        }
        persist()
    }

    func deleteRecord(_ messageId: String) {
        if let existing = entity(messageId) {
            context.delete(existing)
            persist()
        }
    }

    func records(with status: CatchStatus) -> [CaughtRecord] {
        let raw = status.rawValue
        let descriptor = FetchDescriptor<CaughtEntity>(predicate: #Predicate { $0.statusRaw == raw },
                                                       sortBy: [SortDescriptor(\.caughtAt)])
        return ((try? context.fetch(descriptor)) ?? []).map(\.record)
    }

    var rules: [BlockRule] {
        ((try? context.fetch(FetchDescriptor<RuleEntity>())) ?? []).map(\.rule)
    }

    var historyId: String? {
        get { settings.historyId }
        set {
            settings.historyId = newValue
            persist()
        }
    }

    // MARK: Block list

    /// Adds rules; returns the ones that were new.
    @discardableResult
    func addRules(_ new: [BlockRule]) -> [BlockRule] {
        let existing = Set(((try? context.fetch(FetchDescriptor<RuleEntity>())) ?? []).map(\.key))
        var added: [BlockRule] = []
        for rule in new where !existing.contains("\(rule.kind.rawValue):\(rule.value)") {
            context.insert(RuleEntity(rule: rule))
            added.append(rule)
        }
        persist()
        return added
    }

    func removeRule(id: UUID) {
        let descriptor = FetchDescriptor<RuleEntity>(predicate: #Predicate { $0.ruleID == id })
        for entity in (try? context.fetch(descriptor)) ?? [] { context.delete(entity) }
        persist()
    }

    func existingRule(kind: RuleKind, value: String) -> BlockRule? {
        let key = "\(kind.rawValue):\(value.lowercased())"
        let descriptor = FetchDescriptor<RuleEntity>(predicate: #Predicate { $0.key == key })
        return (try? context.fetch(descriptor).first)?.rule
    }

    /// Emails still waiting (or previewed) that a rule caught.
    func waitingRecords(ruleID: UUID) -> [CaughtRecord] {
        [CatchStatus.waiting, .pending, .preview].flatMap(records(with:)).filter { $0.ruleID == ruleID }
    }
}
