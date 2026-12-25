import Foundation

public struct CycleReport: Equatable, Sendable {
    public var caught = 0
    public var previewed = 0
    public var rescued = 0
    public var trashed = 0
    public var adopted = 0
    public var wouldTrash = 0
    /// Emails a Gmail filter labelled that do not strictly match the block list; put back in the inbox.
    public var returned = 0
    /// Emails a Gmail filter sent straight to Trash, now added to the log.
    public var loggedFromTrash = 0
    public var fullScan = false

    public init() {}
}

/// The fixed rules: catch blocked senders, hold for 7 days, check again, then move to Trash.
@MainActor
public final class Cleaner {
    public let mail: MailService
    public let store: CatchStore
    public var timer: HoldTimer
    public var labelName: String
    private let now: () -> Date
    private var labelID: String?

    public init(mail: MailService, store: CatchStore, timer: HoldTimer = HoldTimer(),
                labelName: String = GmailLabel.deletingSoonName, now: @escaping () -> Date = Date.init) {
        self.mail = mail
        self.store = store
        self.timer = timer
        self.labelName = labelName
        self.now = now
    }

    public func deletingSoonLabelID() async throws -> String {
        if let labelID { return labelID }
        let id = try await mail.ensureLabel(named: labelName)
        labelID = id
        return id
    }

    /// Forget the cached label ID (for example after signing in to another account).
    public func reset() {
        labelID = nil
    }

    /// Call when dry run is switched off: the next check scans the whole inbox,
    /// so emails that were only previewed get caught for real.
    public func leaveDryRun() {
        store.historyId = nil
    }

    // MARK: One check

    /// Runs on launch, on wake and every 60 seconds.
    public func runCycle(dryRun: Bool) async throws -> CycleReport {
        var report = CycleReport()
        let label = try await deletingSoonLabelID()

        // 1. Find new inbox emails since the last check.
        var candidates: [String]
        var newHistoryId: String
        if let since = store.historyId {
            do {
                (candidates, newHistoryId) = try await mail.inboxAdditions(since: since)
            } catch MailError.historyExpired {
                newHistoryId = try await mail.currentHistoryId()
                candidates = try await fullScanIDs()
                report.fullScan = true
            }
        } else {
            // First run, or after a long time off: look at the whole inbox for blocked senders.
            newHistoryId = try await mail.currentHistoryId()
            candidates = try await fullScanIDs()
            report.fullScan = true
        }

        // 2. Catch the ones from blocked senders.
        let matcher = SenderMatcher(rules: store.rules)
        var toCatch: [(MessageMeta, BlockRule)] = []
        let fresh = Set(candidates).sorted().filter { id in
            guard let existing = store.record(id) else { return true }
            return existing.status == .preview
        }
        for meta in try await metadata(for: fresh) {
            guard meta.labelIds.contains(GmailLabel.inbox),
                  !meta.labelIds.contains(GmailLabel.starred),
                  let rule = matcher.match(fromHeader: meta.fromHeader),
                  // Rules apply to mail that arrives after blocking. Older inbox mail is only
                  // moved when the user chooses "move them too" while blocking.
                  meta.internalDate >= rule.createdAt.addingTimeInterval(-60) else { continue }
            toCatch.append((meta, rule))
        }
        let caught = try await `catch`(toCatch, dryRun: dryRun)
        if dryRun { report.previewed += caught } else { report.caught += caught }

        if !dryRun {
            // 3. Finish catches that were interrupted (saved locally, Gmail not confirmed).
            report.caught += try await retryPending(label: label)
            // 4. Compare with Gmail: rescues, missing local dates, and emails due for Trash.
            try await reconcile(label: label, dryRun: false, report: &report)
        } else {
            try await reconcile(label: label, dryRun: true, report: &report)
        }
        // 5. Log what the "straight to Trash" filters did, and undo their loose matches.
        try await logFilterTrashed(label: label, dryRun: dryRun, report: &report)

        store.historyId = newHistoryId
        return report
    }

    private func fullScanIDs() async throws -> [String] {
        var ids: [String] = []
        for query in GmailQuery.inboxSearches(for: store.rules) {
            ids += try await mail.listMessageIDs(query: query, labelIds: [])
        }
        return ids
    }

    // MARK: Catching

    /// Moves emails into "Deleting soon" (or records a preview in dry run). Returns how many.
    @discardableResult
    public func `catch`(_ items: [(MessageMeta, BlockRule)], dryRun: Bool) async throws -> Int {
        let label = try await deletingSoonLabelID()
        let time = now()
        var pending: [CaughtRecord] = []
        for (meta, rule) in items {
            // A rescued email comes back only when the user blocks from it again (the sweep
            // never passes rescued emails here).
            if let existing = store.record(meta.id), existing.status != .preview,
               existing.status != .rescued { continue }
            if meta.labelIds.contains(GmailLabel.starred) { continue }
            let address = SenderParser.address(fromHeader: meta.fromHeader) ?? meta.fromHeader
            let record = CaughtRecord(
                messageId: meta.id, threadId: meta.threadId, fromAddress: address,
                fromName: Self.displayName(fromHeader: meta.fromHeader), subject: meta.subject,
                gist: GistCleaner.clean(meta.snippet), receivedAt: meta.internalDate,
                caughtAt: time, enteredAt: time, ruleID: rule.id, ruleText: rule.label,
                status: dryRun ? .preview : .pending, statusChangedAt: time)
            // Saved before touching Gmail, so a crash or lost connection is retried, not repeated.
            store.save(record)
            pending.append(record)
        }
        if dryRun || pending.isEmpty { return pending.count }

        for chunk in stride(from: 0, to: pending.count, by: 500).map({ Array(pending[$0..<min($0 + 500, pending.count)]) }) {
            try await mail.modify(ids: chunk.map(\.messageId), add: [label], remove: [GmailLabel.inbox])
            let confirmed = now()
            for var record in chunk {
                record.status = .waiting
                record.enteredAt = confirmed
                record.statusChangedAt = confirmed
                store.save(record)
            }
        }
        return pending.count
    }

    private func retryPending(label: String) async throws -> Int {
        var count = 0
        for var record in store.records(with: .pending) {
            guard let labels = try await mail.labels(id: record.messageId) else {
                store.deleteRecord(record.messageId)
                continue
            }
            if labels.contains(GmailLabel.starred) || labels.contains(GmailLabel.trash) {
                // Never touch starred emails; forget the half-done catch.
                store.deleteRecord(record.messageId)
                continue
            }
            if !labels.contains(label) || labels.contains(GmailLabel.inbox) {
                try await mail.modify(ids: [record.messageId], add: [label], remove: [GmailLabel.inbox])
            }
            let time = now()
            record.status = .waiting
            record.enteredAt = time
            record.statusChangedAt = time
            store.save(record)
            count += 1
        }
        return count
    }

    // MARK: Checking the "Deleting soon" label

    private func reconcile(label: String, dryRun: Bool, report: inout CycleReport) async throws {
        // Emails still properly waiting in Gmail: labelled, not in the inbox, not starred.
        let stillWaiting = Set(try await mail.listMessageIDs(query: "-in:inbox -is:starred", labelIds: [label]))

        // Local waiting emails that Gmail no longer shows as waiting: rescued or gone.
        for record in store.records(with: .waiting) where !stillWaiting.contains(record.messageId) {
            let labels = try await mail.labels(id: record.messageId)
            apply(RescueCheck.verdict(labels: labels, deletingSoonLabelID: label), to: record, report: &report)
        }

        // Labelled emails Sweepy has no date for: caught by a Gmail filter, labelled by hand,
        // or local data lost. Their 7 days start now.
        let time = now()
        let rules = store.rules
        let matcher = SenderMatcher(rules: rules)
        var adoptedIDs = Set<String>()
        for id in stillWaiting.sorted() {
            if let existing = store.record(id), existing.status != .preview { continue }
            guard let meta = try? await mail.metadata(id: id) else { continue }
            let address = SenderParser.address(fromHeader: meta.fromHeader) ?? meta.fromHeader
            let rule = matcher.match(address: address)
            if rule == nil && FilterPlanner.looselyMatches(address: address, rules: rules) {
                // A Gmail filter matched more loosely than Sweepy would (myshop.com for shop.com):
                // not a blocked sender, so it goes back to the inbox.
                if !dryRun {
                    try await mail.modify(ids: [id], add: [GmailLabel.inbox], remove: [label])
                    report.returned += 1
                }
                continue
            }
            let existing = store.record(id)
            adoptedIDs.insert(id)
            store.save(CaughtRecord(
                messageId: id, threadId: meta.threadId, fromAddress: address,
                fromName: Self.displayName(fromHeader: meta.fromHeader), subject: meta.subject,
                gist: GistCleaner.clean(meta.snippet), receivedAt: meta.internalDate,
                caughtAt: existing?.caughtAt ?? time, enteredAt: time, ruleID: existing?.ruleID ?? rule?.id,
                ruleText: existing?.ruleText ?? rule?.label ?? "Found in Deleting soon",
                status: .waiting, statusChangedAt: time))
            report.adopted += 1
        }

        // Due emails: check Gmail once more, then move to Trash.
        for record in store.records(with: .waiting)
        where stillWaiting.contains(record.messageId)
            && timer.isDue(enteredAt: record.enteredAt, now: now()) {
            let labels = try await mail.labels(id: record.messageId)
            let verdict = RescueCheck.verdict(labels: labels, deletingSoonLabelID: label)
            guard verdict == .keep else {
                apply(verdict, to: record, report: &report)
                continue
            }
            if dryRun {
                report.wouldTrash += 1
                continue
            }
            do {
                try await mail.trash(id: record.messageId)
            } catch MailError.notFound {
                // Already gone.
            }
            var done = record
            done.status = .deleted
            done.statusChangedAt = now()
            store.save(done)
            report.trashed += 1
        }
    }

    /// Emails in Trash with the "Deleting soon" label that Sweepy has no record of: a Gmail
    /// filter set to "straight to Trash" put them there, maybe while this Mac was off.
    /// They are added to the log as deleted. One that only Gmail's looser matching caught
    /// (myshop.com for shop.com) goes back to the inbox.
    private func logFilterTrashed(label: String, dryRun: Bool, report: inout CycleReport) async throws {
        let ids = try await mail.listMessageIDs(query: "in:trash", labelIds: [label])
        let unknown = ids.filter { store.record($0) == nil }.sorted()
        guard !unknown.isEmpty else { return }
        let rules = store.rules
        let matcher = SenderMatcher(rules: rules)
        for meta in try await metadata(for: unknown) {
            let address = SenderParser.address(fromHeader: meta.fromHeader) ?? meta.fromHeader
            let rule = matcher.match(address: address)
            if rule == nil && FilterPlanner.looselyMatches(address: address, rules: rules) {
                if !dryRun {
                    try await mail.untrash(id: meta.id)
                    try await mail.modify(ids: [meta.id], add: [GmailLabel.inbox], remove: [label])
                    report.returned += 1
                }
                continue
            }
            store.save(CaughtRecord(
                messageId: meta.id, threadId: meta.threadId, fromAddress: address,
                fromName: Self.displayName(fromHeader: meta.fromHeader), subject: meta.subject,
                gist: GistCleaner.clean(meta.snippet), receivedAt: meta.internalDate,
                caughtAt: meta.internalDate, enteredAt: meta.internalDate, ruleID: rule?.id,
                ruleText: (rule?.label ?? "Gmail filter") + " (straight to Trash)",
                status: .deleted, statusChangedAt: meta.internalDate))
            report.loggedFromTrash += 1
        }
    }

    private func apply(_ verdict: WaitingVerdict, to record: CaughtRecord, report: inout CycleReport) {
        var updated = record
        switch verdict {
        case .keep: return
        case .rescue:
            updated.status = .rescued
            report.rescued += 1
        case .gone:
            updated.status = .deleted
        }
        updated.statusChangedAt = now()
        store.save(updated)
    }

    // MARK: User actions

    /// "Rescue" button: back to the inbox, label removed, never caught again.
    public func rescue(_ ids: [String]) async throws {
        let label = try await deletingSoonLabelID()
        let records = ids.compactMap(store.record)
        let live = records.filter { $0.status == .waiting || $0.status == .pending }.map(\.messageId)
        if !live.isEmpty {
            try await mail.modify(ids: live, add: [GmailLabel.inbox], remove: [label])
        }
        for var record in records where record.status != .deleted {
            record.status = .rescued
            record.statusChangedAt = now()
            store.save(record)
        }
    }

    /// Undo of a block: puts the emails back in the inbox and removes them from the log.
    public func undoCatch(_ ids: [String]) async throws {
        let label = try await deletingSoonLabelID()
        let records = ids.compactMap(store.record)
        let live = records.filter { $0.status == .waiting || $0.status == .pending }.map(\.messageId)
        if !live.isEmpty {
            try await mail.modify(ids: live, add: [GmailLabel.inbox], remove: [label])
        }
        for record in records where record.status != .deleted && record.status != .rescued {
            store.deleteRecord(record.messageId)
        }
    }

    /// Inbox emails from senders that a rule matches (strict check), skipping starred and rescued.
    /// Rescued emails count again if they are in `including` (the ones you are blocking from),
    /// or if the rule that filtered them is gone (the sender was unblocked since, which put
    /// them back in the inbox: blocking again is a new decision).
    /// `progress` is told (done, total) while the emails are read, for a progress bar.
    public func inboxMatches(for rule: BlockRule, including: Set<String> = [],
                             progress: ((Int, Int) -> Void)? = nil) async throws -> [MessageMeta] {
        let matcher = SenderMatcher(rules: [rule])
        var ids: [String] = []
        for query in GmailQuery.inboxSearches(for: [rule]) {
            ids += try await mail.listMessageIDs(query: query, labelIds: [])
        }
        let liveRules = Set(store.rules.map(\.id))
        ids = ids.filter { id in
            guard let existing = store.record(id) else { return true }
            if existing.status == .preview { return true }
            guard existing.status == .rescued else { return false }
            let ruleGone = existing.ruleID.map { !liveRules.contains($0) } ?? true
            return including.contains(id) || ruleGone
        }
        let metas = try await metadata(for: ids, parallel: 5, progress: progress)
        return metas.filter {
            $0.labelIds.contains(GmailLabel.inbox)
                && !$0.labelIds.contains(GmailLabel.starred)
                && matcher.match(fromHeader: $0.fromHeader) != nil
        }
    }

    /// Fetches headers for many emails, `parallel` at a time, keeping the original order.
    /// Emails that no longer exist are skipped.
    public func metadata(for ids: [String], parallel: Int = 10,
                         progress: ((Int, Int) -> Void)? = nil) async throws -> [MessageMeta] {
        var found: [String: MessageMeta] = [:]
        var done = 0
        progress?(0, ids.count)
        // Keeps `parallel` requests going: as soon as one finishes the next starts, so one
        // slow email never holds up the others, and the count moves with every email.
        try await withThrowingTaskGroup(of: MessageMeta?.self) { group in
            var next = 0
            func startNext() {
                guard next < ids.count else { return }
                let id = ids[next]
                next += 1
                group.addTask { @MainActor in
                    do { return try await self.mail.metadata(id: id) } catch MailError.notFound { return nil }
                }
            }
            for _ in 0..<min(parallel, ids.count) { startNext() }
            while let meta = try await group.next() {
                if let meta { found[meta.id] = meta }
                done += 1
                progress?(done, ids.count)
                startNext()
            }
        }
        return ids.compactMap { found[$0] }
    }

    /// The display name part of a From header, without quotes.
    nonisolated public static func displayName(fromHeader: String) -> String {
        guard let open = fromHeader.lastIndex(of: "<") else { return "" }
        return fromHeader[..<open].trimmingCharacters(in: CharacterSet(charactersIn: " \t\""))
    }
}
