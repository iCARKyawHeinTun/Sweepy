import XCTest
@testable import SweepyCore

final class HoldTimerTests: XCTestCase {
    let start = Date(timeIntervalSince1970: 1_800_000_000)
    let timer = HoldTimer()
    let hour: TimeInterval = 3600

    func testDaysLeftCountsDown() {
        XCTAssertEqual(timer.daysLeft(enteredAt: start, now: start), 7)
        XCTAssertEqual(timer.daysLeft(enteredAt: start, now: start + hour), 7)
        XCTAssertEqual(timer.daysLeft(enteredAt: start, now: start + 6 * 86_400 + hour), 1)
        XCTAssertEqual(timer.daysLeft(enteredAt: start, now: start + 7 * 86_400), 0)
        XCTAssertEqual(timer.daysLeft(enteredAt: start, now: start + 30 * 86_400), 0)
    }

    func testLongerWaitingTime() {
        let month = HoldTimer(holdDays: 30)
        XCTAssertEqual(month.daysLeft(enteredAt: start, now: start + 5 * 86_400), 25)
        XCTAssertFalse(month.isDue(enteredAt: start, now: start + 29 * 86_400))
        XCTAssertTrue(month.isDue(enteredAt: start, now: start + 30 * 86_400))
    }

    func testDueExactlyAfterSevenDays() {
        XCTAssertFalse(timer.isDue(enteredAt: start, now: start + 7 * 86_400 - 1))
        XCTAssertTrue(timer.isDue(enteredAt: start, now: start + 7 * 86_400))
        XCTAssertEqual(timer.deadline(enteredAt: start), start + 7 * 86_400)
    }
}

final class RescueVerdictTests: XCTestCase {
    let label = "Label_1"

    func testVerdicts() {
        XCTAssertEqual(RescueCheck.verdict(labels: [label], deletingSoonLabelID: label), .keep)
        XCTAssertEqual(RescueCheck.verdict(labels: [label, "UNREAD"], deletingSoonLabelID: label), .keep)
        XCTAssertEqual(RescueCheck.verdict(labels: [], deletingSoonLabelID: label), .rescue)
        XCTAssertEqual(RescueCheck.verdict(labels: [label, "STARRED"], deletingSoonLabelID: label), .rescue)
        XCTAssertEqual(RescueCheck.verdict(labels: [label, "INBOX"], deletingSoonLabelID: label), .rescue)
        XCTAssertEqual(RescueCheck.verdict(labels: [label, "TRASH"], deletingSoonLabelID: label), .gone)
        XCTAssertEqual(RescueCheck.verdict(labels: nil, deletingSoonLabelID: label), .gone)
    }
}

final class TextTests: XCTestCase {
    func testGistCleanup() {
        XCTAssertEqual(GistCleaner.clean("Tom &amp; Jerry&#39;s   sale\u{200C}\u{034F} &nbsp;today"), "Tom & Jerry's sale today")
        XCTAssertEqual(GistCleaner.clean("&lt;b&gt; &#x41; &quot;q&quot;"), "<b> A \"q\"")
        XCTAssertEqual(GistCleaner.clean("Unknown &bogus; stays"), "Unknown &bogus; stays")
    }

    func testGistIsAtMost200Characters() {
        let long = String(repeating: "word ", count: 100)
        let gist = GistCleaner.clean(long)
        XCTAssertLessThanOrEqual(gist.count, 200)
        XCTAssertTrue(gist.hasSuffix("…"))
        XCTAssertEqual(GistCleaner.clean(String(repeating: "a", count: 200)).count, 200)
    }

    func testCSVEscaping() {
        XCTAssertEqual(CSVExport.field("plain"), "plain")
        XCTAssertEqual(CSVExport.field("a, b"), "\"a, b\"")
        XCTAssertEqual(CSVExport.field("say \"hi\""), "\"say \"\"hi\"\"\"")
        XCTAssertEqual(CSVExport.field("=SUM(A1)"), "'=SUM(A1)")
    }
}
