import XCTest
@testable import Strand

final class DayRolloverTests: XCTestCase {
    func testARootPageOpensOnTheNewDay() {
        for shown in ["2026-12-31", "2026-12-20"] {
            XCTAssertEqual(DayRollover.day(showing: shown, previousToday: "2026-12-31", today: "2027-01-01", isRoot: true), "2027-01-01")
        }
    }

    func testAPushedPageFollowsOnlyWhatWasToday() {
        XCTAssertEqual(DayRollover.day(showing: "2026-12-31", previousToday: "2026-12-31", today: "2027-01-01", isRoot: false), "2027-01-01")
        XCTAssertEqual(DayRollover.day(showing: "2026-12-20", previousToday: "2026-12-31", today: "2027-01-01", isRoot: false), "2026-12-20")
    }

    func testBrowsingAnOlderDayIsLeftAloneWithinTheDay() {
        XCTAssertEqual(DayRollover.day(showing: "2026-12-20", previousToday: "2027-01-01", today: "2027-01-01", isRoot: true), "2026-12-20")
    }

    func testASwipeStaysBetweenTheFirstRecordedDayAndToday() {
        XCTAssertEqual(DayRollover.swiped(from: "2027-01-01", by: -1, today: "2027-01-01", earliest: "2026-11-01"), "2026-12-31")
        XCTAssertEqual(DayRollover.swiped(from: "2027-01-01", by: 1, today: "2027-01-01", earliest: nil), "2027-01-01")
        XCTAssertEqual(DayRollover.swiped(from: "2026-11-01", by: -1, today: "2027-01-01", earliest: "2026-11-01"), "2026-11-01")
    }
}
