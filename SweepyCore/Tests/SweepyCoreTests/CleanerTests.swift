import XCTest
@testable import SweepyCore

@MainActor
final class CleanerTests: XCTestCase {
    var mail: FakeMail!
    var store: MemoryStore!
    var clock: TestClock!
    var cleaner: Cleaner!
    var label: String { mail.labelsByName[GmailLabel.deletingSoonName]! }

    override func setUp() async throws {
        mail = FakeMail()
        store = MemoryStore()
        clock = TestClock()
        store.rules = [BlockRule(kind: .domain, value: "shop.com")]
        let clock = self.clock!
        cleaner = Cleaner(mail: mail, store: store, now: { clock.now })
        // First check: remembers where Gmail's history is.
        _ = try await cleaner.runCycle(dryRun: false)
    }

    // MARK: Catching

    func testCatchesBlockedSenderAndLogsIt() async throws {
        mail.deliver("m1", from: "Shop <deals@mail.shop.com>", subject: "Sale", snippet: "50% off &amp; more")
        mail.deliver("m2", from: "Friend <friend@myshop.com>")
        let report = try await cleaner.runCycle(dryRun: false)

        XCTAssertEqual(report.caught, 1)
        XCTAssertEqual(mail.messages["m1"]?.labelIds.contains(label), true)
        XCTAssertEqual(mail.messages["m1"]?.labelIds.contains(GmailLabel.inbox), false)
        XCTAssertEqual(mail.messages["m2"]?.labelIds.contains(GmailLabel.inbox), true)
        let record = try XCTUnwrap(store.record("m1"))
        XCTAssertEqual(record.status, .waiting)
        XCTAssertEqual(record.fromAddress, "deals@mail.shop.com")
        XCTAssertEqual(record.fromName, "Shop")
        XCTAssertEqual(record.gist, "50% off & more")
        XCTAssertEqual(record.ruleText, "Domain: shop.com")
        XCTAssertEqual(record.enteredAt, clock.now)
    }

    func testCreatesLabelWhenMissing() {
        XCTAssertNotNil(mail.labelsByName[GmailLabel.deletingSoonName])
    }

    func testActsOnSingleMessagesOnly() async throws {
        mail.deliver("m1", from: "deals@shop.com")
        _ = try await cleaner.runCycle(dryRun: false)
        XCTAssertEqual(mail.modifyCalls.last?.ids, ["m1"])
    }

    func testNeverTouchesStarred() async throws {
        mail.deliver("m1", from: "deals@shop.com", starred: true)
        let report = try await cleaner.runCycle(dryRun: false)
        XCTAssertEqual(report.caught, 0)
        XCTAssertTrue(mail.modifyCalls.isEmpty)
        XCTAssertNil(store.record("m1"))
    }

    func testNeverProcessesTwice() async throws {
        mail.deliver("m1", from: "deals@shop.com")
        _ = try await cleaner.runCycle(dryRun: false)
        store.historyId = "100" // Gmail reports the same arrival again
        _ = try await cleaner.runCycle(dryRun: false)
        XCTAssertEqual(mail.modifyCalls.count, 1)
    }

    func testInterruptedCatchIsRetried() async throws {
        mail.deliver("m1", from: "deals@shop.com")
        mail.failNextModify = true
        do {
            _ = try await cleaner.runCycle(dryRun: false)
            XCTFail("expected the offline error")
        } catch {}
        XCTAssertEqual(store.record("m1")?.status, .pending)
        _ = try await cleaner.runCycle(dryRun: false)
        XCTAssertEqual(store.record("m1")?.status, .waiting)
        XCTAssertEqual(mail.messages["m1"]?.labelIds.contains(GmailLabel.inbox), false)
        XCTAssertEqual(mail.modifyCalls.count, 1)
    }

    func testDryRunChangesNothing() async throws {
        mail.deliver("m1", from: "deals@shop.com")
        let report = try await cleaner.runCycle(dryRun: true)
        XCTAssertEqual(report.previewed, 1)
        XCTAssertTrue(mail.modifyCalls.isEmpty)
        XCTAssertEqual(store.record("m1")?.status, .preview)

        // Switching dry run off catches the previewed email for real.
        cleaner.leaveDryRun()
        _ = try await cleaner.runCycle(dryRun: false)
        XCTAssertEqual(store.record("m1")?.status, .waiting)
    }

    // MARK: 7 days, then Trash

    func testTrashesAfterSevenDaysNotBefore() async throws {
        mail.deliver("m1", from: "deals@shop.com")
        _ = try await cleaner.runCycle(dryRun: false)

        clock.advance(days: 6.9)
        _ = try await cleaner.runCycle(dryRun: false)
        XCTAssertTrue(mail.trashCalls.isEmpty)

        clock.advance(days: 0.2)
        let report = try await cleaner.runCycle(dryRun: false)
        XCTAssertEqual(report.trashed, 1)
        XCTAssertEqual(mail.trashCalls, ["m1"])
        XCTAssertEqual(store.record("m1")?.status, .deleted)
        XCTAssertNotNil(mail.messages["m1"], "moved to Trash, never deleted permanently")
    }

    // MARK: Rescue

    func testRemovedLabelMeansRescued() async throws {
        try await rescueScenario { self.mail.userEdit("m1", remove: [self.label]) }
    }

    func testStarredMeansRescued() async throws {
        try await rescueScenario { self.mail.userEdit("m1", add: [GmailLabel.starred]) }
    }

    func testMovedBackToInboxMeansRescued() async throws {
        try await rescueScenario { self.mail.userEdit("m1", add: [GmailLabel.inbox]) }
    }

    /// The user changes the email on their phone on day 6; on day 8 it must not be trashed.
    private func rescueScenario(_ userAction: () -> Void) async throws {
        mail.deliver("m1", from: "deals@shop.com")
        _ = try await cleaner.runCycle(dryRun: false)
        clock.advance(days: 6)
        userAction()
        clock.advance(days: 2)
        let report = try await cleaner.runCycle(dryRun: false)
        XCTAssertEqual(report.rescued, 1)
        XCTAssertTrue(mail.trashCalls.isEmpty)
        XCTAssertEqual(store.record("m1")?.status, .rescued)
    }

    func testRescueRightBeforeTrashIsRespected() async throws {
        mail.deliver("m1", from: "deals@shop.com")
        _ = try await cleaner.runCycle(dryRun: false)
        clock.advance(days: 8)
        // The list says "still waiting"; the user stars it just before the final check.
        mail.beforeLabelsCheck = { self.mail.userEdit("m1", add: [GmailLabel.starred]) }
        _ = try await cleaner.runCycle(dryRun: false)
        XCTAssertTrue(mail.trashCalls.isEmpty)
        XCTAssertEqual(store.record("m1")?.status, .rescued)
    }

    func testRescuedEmailIsNeverCaughtAgain() async throws {
        mail.deliver("m1", from: "deals@shop.com")
        _ = try await cleaner.runCycle(dryRun: false)
        mail.userEdit("m1", add: [GmailLabel.inbox], remove: [label])
        _ = try await cleaner.runCycle(dryRun: false)
        XCTAssertEqual(store.record("m1")?.status, .rescued)

        // Even a full rescan (history expired) leaves it alone.
        mail.historyExpired = true
        _ = try await cleaner.runCycle(dryRun: false)
        XCTAssertEqual(mail.messages["m1"]?.labelIds.contains(GmailLabel.inbox), true)
        XCTAssertEqual(mail.modifyCalls.count, 1)
    }

    func testRescueButton() async throws {
        mail.deliver("m1", from: "deals@shop.com")
        _ = try await cleaner.runCycle(dryRun: false)
        try await cleaner.rescue(["m1"])
        XCTAssertEqual(mail.messages["m1"]?.labelIds.contains(GmailLabel.inbox), true)
        XCTAssertEqual(mail.messages["m1"]?.labelIds.contains(label), false)
        XCTAssertEqual(store.record("m1")?.status, .rescued)
    }

    /// Blocking again from a rescued email moves that email; other rescued emails stay.
    func testBlockingFromRescuedEmailMovesIt() async throws {
        mail.deliver("m1", from: "deals@shop.com")
        mail.deliver("m2", from: "deals@shop.com")
        _ = try await cleaner.runCycle(dryRun: false)
        try await cleaner.rescue(["m1", "m2"])
        let rule = BlockRule(kind: .domain, value: "shop.com")

        let skipped = try await cleaner.inboxMatches(for: rule)
        XCTAssertEqual(skipped.map(\.id), [])
        let matches = try await cleaner.inboxMatches(for: rule, including: ["m1"])
        XCTAssertEqual(matches.map(\.id), ["m1"])

        try await cleaner.catch(matches.map { ($0, rule) }, dryRun: false)
        XCTAssertEqual(store.record("m1")?.status, .waiting)
        XCTAssertEqual(mail.messages["m1"]?.labelIds.contains(GmailLabel.inbox), false)
        XCTAssertEqual(store.record("m2")?.status, .rescued)
        XCTAssertEqual(mail.messages["m2"]?.labelIds.contains(GmailLabel.inbox), true)
    }

    /// Unblocking puts waiting emails back; blocking again counts all of them, not one by one.
    func testBlockingAgainAfterUnblockCountsAllReturnedEmails() async throws {
        mail.deliver("m1", from: "deals@shop.com")
        mail.deliver("m2", from: "deals@shop.com")
        _ = try await cleaner.runCycle(dryRun: false)
        try await cleaner.rescue(["m1", "m2"])  // what Unblock does with waiting emails
        store.rules = []                         // the sender is unblocked

        let rule = BlockRule(kind: .domain, value: "shop.com")
        let matches = try await cleaner.inboxMatches(for: rule)
        XCTAssertEqual(Set(matches.map(\.id)), ["m1", "m2"])
    }

    func testEmailTrashedElsewhereIsLoggedAsDeleted() async throws {
        mail.deliver("m1", from: "deals@shop.com")
        _ = try await cleaner.runCycle(dryRun: false)
        mail.userEdit("m1", add: [GmailLabel.trash])
        _ = try await cleaner.runCycle(dryRun: false)
        XCTAssertEqual(store.record("m1")?.status, .deleted)
        XCTAssertTrue(mail.trashCalls.isEmpty)
    }

    // MARK: Catch-up

    func testCatchUpAfterMacWasOff() async throws {
        mail.deliver("m1", from: "deals@shop.com")
        _ = try await cleaner.runCycle(dryRun: false)
        // Mac off for 10 days; meanwhile another email arrives and history expires.
        clock.advance(days: 10)
        mail.deliver("m2", from: "news@shop.com")
        mail.historyExpired = true
        let report = try await cleaner.runCycle(dryRun: false)
        XCTAssertTrue(report.fullScan)
        XCTAssertEqual(report.trashed, 1)
        XCTAssertEqual(report.caught, 1)
        XCTAssertEqual(store.record("m1")?.status, .deleted)
        XCTAssertEqual(store.record("m2")?.status, .waiting)
    }

    func testMissingLocalDateRestartsSevenDays() async throws {
        mail.deliver("m1", from: "deals@shop.com")
        _ = try await cleaner.runCycle(dryRun: false)
        store.deleteRecord("m1") // local data lost, Gmail still has the label
        clock.advance(days: 9)

        let report = try await cleaner.runCycle(dryRun: false)
        XCTAssertEqual(report.adopted, 1)
        XCTAssertTrue(mail.trashCalls.isEmpty)
        XCTAssertEqual(store.record("m1")?.enteredAt, clock.now)
        XCTAssertEqual(store.record("m1")?.status, .waiting)

        clock.advance(days: 7)
        _ = try await cleaner.runCycle(dryRun: false)
        XCTAssertEqual(mail.trashCalls, ["m1"])
    }

    func testFullScanLeavesMailFromBeforeTheBlock() async throws {
        let mail = FakeMail()
        let store = MemoryStore()
        mail.deliver("before", from: "deals@shop.com", date: Date().addingTimeInterval(-86_400))
        store.rules = [BlockRule(kind: .address, value: "deals@shop.com")]
        mail.deliver("old", from: "deals@shop.com")
        mail.deliver("lookalike", from: "deals@shop.com.evil.net")
        let cleaner = Cleaner(mail: mail, store: store)
        let report = try await cleaner.runCycle(dryRun: false)
        XCTAssertTrue(report.fullScan)
        XCTAssertEqual(report.caught, 1)
        XCTAssertEqual(store.record("old")?.status, .waiting)
        XCTAssertNil(store.record("lookalike"))
        XCTAssertNil(store.record("before"), "existing mail stays unless the user moves it")
    }

    // MARK: Block flow helpers

    func testUndoRestoresMovedEmails() async throws {
        mail.deliver("m1", from: "deals@shop.com")
        mail.deliver("m2", from: "deals@shop.com")
        _ = try await cleaner.runCycle(dryRun: false)
        try await cleaner.undoCatch(["m1", "m2"])
        XCTAssertEqual(mail.messages["m1"]?.labelIds.contains(GmailLabel.inbox), true)
        XCTAssertEqual(mail.messages["m2"]?.labelIds.contains(label), false)
        XCTAssertNil(store.record("m1"))
    }

    func testInboxMatchesUsesStrictCheck() async throws {
        let rule = BlockRule(kind: .domain, value: "other.com")
        mail.deliver("a", from: "x@other.com")
        mail.deliver("b", from: "x@another.com")
        mail.deliver("c", from: "x@other.com", starred: true)
        let matches = try await cleaner.inboxMatches(for: rule)
        XCTAssertEqual(matches.map(\.id), ["a"])
    }

    // MARK: Gmail filters

    /// What a Gmail filter does on Google's side: the email never enters the inbox.
    private func filterDelivers(_ id: String, from: String) {
        mail.deliver(id, from: from)
        mail.userEdit(id, add: [label], remove: [GmailLabel.inbox])
    }

    func testEmailCaughtByFilterIsLoggedWithItsRule() async throws {
        filterDelivers("f1", from: "News <news@mail.shop.com>")
        let report = try await cleaner.runCycle(dryRun: false)
        XCTAssertEqual(report.adopted, 1)
        let record = try XCTUnwrap(store.record("f1"))
        XCTAssertEqual(record.status, .waiting)
        XCTAssertEqual(record.ruleText, "Domain: shop.com")
        XCTAssertEqual(record.enteredAt, clock.now)
    }

    func testLookalikeCaughtByLooseFilterGoesBackToInbox() async throws {
        filterDelivers("f2", from: "friend@myshop.com")
        let report = try await cleaner.runCycle(dryRun: false)
        XCTAssertEqual(report.returned, 1)
        XCTAssertNil(store.record("f2"))
        XCTAssertEqual(mail.messages["f2"]?.labelIds.contains(GmailLabel.inbox), true)
        XCTAssertEqual(mail.messages["f2"]?.labelIds.contains(label), false)
    }

    func testEmailLabelledByHandIsKept() async throws {
        filterDelivers("h1", from: "someone@unrelated.org")
        let report = try await cleaner.runCycle(dryRun: false)
        XCTAssertEqual(report.adopted, 1)
        XCTAssertEqual(store.record("h1")?.ruleText, "Found in Deleting soon")
    }

    // MARK: Filters set to "straight to Trash"

    func testEmailTrashedByFilterIsLoggedOnce() async throws {
        let received = clock.now.addingTimeInterval(-90 * 86_400) // while the Mac was off
        mail.deliverFilteredToTrash("t1", from: "Shop <deals@shop.com>", label: label, date: received)
        let report = try await cleaner.runCycle(dryRun: false)
        XCTAssertEqual(report.loggedFromTrash, 1)
        let record = try XCTUnwrap(store.record("t1"))
        XCTAssertEqual(record.status, .deleted)
        XCTAssertEqual(record.receivedAt, received)
        XCTAssertEqual(record.ruleText, "Domain: shop.com (straight to Trash)")
        XCTAssertTrue(mail.trashCalls.isEmpty)
        XCTAssertTrue(mail.untrashCalls.isEmpty)

        let again = try await cleaner.runCycle(dryRun: false)
        XCTAssertEqual(again.loggedFromTrash, 0)
    }

    func testLookalikeTrashedByFilterComesBack() async throws {
        mail.deliverFilteredToTrash("t2", from: "friend@myshop.com", label: label)
        let report = try await cleaner.runCycle(dryRun: false)
        XCTAssertEqual(report.returned, 1)
        let labels = try XCTUnwrap(mail.messages["t2"]?.labelIds)
        XCTAssertEqual(labels, [GmailLabel.inbox])
        XCTAssertNil(store.record("t2"))
    }

    func testLookalikeInTrashStaysInDryRun() async throws {
        mail.deliverFilteredToTrash("t3", from: "friend@myshop.com", label: label)
        _ = try await cleaner.runCycle(dryRun: true)
        XCTAssertTrue(mail.untrashCalls.isEmpty)
    }

    func testEmailSweepyTrashedIsNotLoggedTwice() async throws {
        mail.deliver("w1", from: "deals@shop.com")
        _ = try await cleaner.runCycle(dryRun: false)
        clock.advance(days: 8)
        let report = try await cleaner.runCycle(dryRun: false)
        XCTAssertEqual(report.trashed, 1)
        XCTAssertEqual(report.loggedFromTrash, 0)
        XCTAssertEqual(store.record("w1")?.ruleText, "Domain: shop.com")
    }
}
