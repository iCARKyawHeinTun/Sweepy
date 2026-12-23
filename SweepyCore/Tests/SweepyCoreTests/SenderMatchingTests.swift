import XCTest
@testable import SweepyCore

final class SenderMatchingTests: XCTestCase {
    let addressRule = BlockRule(kind: .address, value: "News@Promo.example")
    let domainRule = BlockRule(kind: .domain, value: "shop.com")

    func testReadsRealAddressNotDisplayName() {
        XCTAssertEqual(SenderParser.address(fromHeader: "Shop Team <deals@shop.com>"), "deals@shop.com")
        XCTAssertEqual(SenderParser.address(fromHeader: "\"deals@shop.com\" <friend@other.net>"), "friend@other.net")
        XCTAssertEqual(SenderParser.address(fromHeader: "\"A <x@shop.com>\" <real@other.net>"), "real@other.net")
        XCTAssertEqual(SenderParser.address(fromHeader: "plain@Shop.COM"), "plain@shop.com")
        XCTAssertEqual(SenderParser.address(fromHeader: "plain@shop.com (Shop)"), "plain@shop.com")
        XCTAssertNil(SenderParser.address(fromHeader: "No address here"))
    }

    func testDisplayNameCannotTriggerMatch() {
        let matcher = SenderMatcher(rules: [domainRule])
        XCTAssertNil(matcher.match(fromHeader: "\"deals@shop.com\" <friend@other.net>"))
        XCTAssertNil(matcher.match(fromHeader: "shop.com <friend@other.net>"))
    }

    func testAddressRuleIgnoresCase() {
        let matcher = SenderMatcher(rules: [addressRule])
        XCTAssertEqual(matcher.match(address: "NEWS@promo.EXAMPLE"), addressRule)
        XCTAssertNil(matcher.match(address: "other@promo.example"))
    }

    func testDomainRuleCoversSubdomains() {
        let matcher = SenderMatcher(rules: [domainRule])
        XCTAssertEqual(matcher.match(address: "a@shop.com"), domainRule)
        XCTAssertEqual(matcher.match(address: "a@mail.shop.com"), domainRule)
        XCTAssertEqual(matcher.match(address: "a@x.y.SHOP.com"), domainRule)
    }

    func testDomainRuleRejectsLookalikes() {
        let matcher = SenderMatcher(rules: [domainRule])
        XCTAssertNil(matcher.match(address: "a@myshop.com"))
        XCTAssertNil(matcher.match(address: "a@shop.com.evil.net"))
        XCTAssertNil(matcher.match(address: "a@shop.co"))
        XCTAssertNil(matcher.match(address: "shop.com@other.net"))
    }

    func testAddressRuleWinsOverDomainRule() {
        let specific = BlockRule(kind: .address, value: "a@shop.com")
        let matcher = SenderMatcher(rules: [domainRule, specific])
        XCTAssertEqual(matcher.match(address: "a@shop.com"), specific)
        XCTAssertEqual(matcher.match(address: "b@shop.com"), domainRule)
    }

    func testPublicProviders() {
        XCTAssertTrue(PublicProviders.contains("gmail.com"))
        XCTAssertTrue(PublicProviders.contains("Outlook.com"))
        XCTAssertTrue(PublicProviders.contains("yahoo.co.uk"))
        XCTAssertTrue(PublicProviders.contains("icloud.com"))
        XCTAssertFalse(PublicProviders.contains("shop.com"))
    }

    func testPastingManyEntries() {
        let text = """
        news@shop.com, Deals Team <deals@store.example>
        @promo.example; *.ads.example
        weird-entry  another.example
        friend@gmail.com gmail.com
        news@SHOP.com
        """
        let parsed = RuleInputParser.parse(text)
        let entries = parsed.rules.map { "\($0.kind.rawValue):\($0.value)" }
        XCTAssertEqual(entries, [
            "address:news@shop.com", "address:deals@store.example", "domain:promo.example",
            "domain:ads.example", "domain:another.example", "address:friend@gmail.com",
        ])
        XCTAssertEqual(parsed.invalid, ["weird-entry"])
        XCTAssertEqual(parsed.publicDomains, ["gmail.com"])
    }

    func testSearchQueriesAreChunked() {
        let rules = (0..<30).map { BlockRule(kind: .domain, value: "d\($0).example") }
        let queries = GmailQuery.inboxSearches(for: rules, chunkSize: 25)
        XCTAssertEqual(queries.count, 2)
        XCTAssertTrue(queries[0].hasPrefix("in:inbox -is:starred from:("))
    }
}
