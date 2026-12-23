import XCTest
@testable import SweepyCore

final class FilterPlannerTests: XCTestCase {
    func testPlanMatchesBlockListExactly() {
        let rules = [BlockRule(kind: .domain, value: "shop.com"), BlockRule(kind: .address, value: "a@b.org")]
        let existing = [
            SweepyFilter(id: "1", from: "shop.com"),
            SweepyFilter(id: "2", from: "Shop.com"),      // duplicate
            SweepyFilter(id: "3", from: "old@unblocked.net"), // sender was unblocked
        ]
        let plan = FilterPlanner.plan(rules: rules, existing: existing)
        XCTAssertEqual(plan.create, ["a@b.org"])
        XCTAssertEqual(plan.delete, ["2", "3"])
    }

    func testNothingToDoWhenInStep() {
        let rules = [BlockRule(kind: .domain, value: "shop.com")]
        let plan = FilterPlanner.plan(rules: rules, existing: [SweepyFilter(id: "1", from: "shop.com")])
        XCTAssertEqual(plan, FilterPlanner.Plan(create: [], delete: []))
    }

    func testLooseMatch() {
        let rules = [BlockRule(kind: .domain, value: "shop.com")]
        XCTAssertTrue(FilterPlanner.looselyMatches(address: "x@myshop.com", rules: rules))
        XCTAssertFalse(FilterPlanner.looselyMatches(address: "x@other.net", rules: rules))
    }

    func testSwitchingToTrashReplacesFilters() {
        let rules = [BlockRule(kind: .domain, value: "shop.com")]
        let existing = [SweepyFilter(id: "1", from: "shop.com", trashes: false)]
        let plan = FilterPlanner.plan(rules: rules, existing: existing, trash: true)
        XCTAssertEqual(plan, FilterPlanner.Plan(create: ["shop.com"], delete: ["1"]))
        let inStep = FilterPlanner.plan(rules: rules, existing: [SweepyFilter(id: "2", from: "shop.com", trashes: true)], trash: true)
        XCTAssertEqual(inStep, FilterPlanner.Plan(create: [], delete: []))
    }
}
