import XCTest
import WhoopStore
import StrandDesign
@testable import Strand

/// The usual range beside each sleep stage: the middle half of the user's own nights, and nothing at all when
/// there are too few of them.
final class SleepStageTypicalsTests: XCTestCase {
    private func night(_ day: String, deep: Double?, rem: Double? = 90, light: Double? = nil,
                       efficiency: Double? = 0.9) -> DailyMetric {
        // 432 min asleep in 480 in bed, whatever the deep sleep.
        DailyMetric(day: day, totalSleepMin: 432, efficiency: efficiency, deepMin: deep, remMin: rem,
                    lightMin: light ?? deep.map { 432 - 90 - $0 }, disturbances: nil, restingHr: nil, avgHrv: nil,
                    recovery: nil, strain: nil, exerciseCount: nil)
    }
    private func build(_ days: [DailyMetric]) -> SleepStageTypicals {
        SleepStageTypicals.build(days: days, wakeDay: "2026-11-20", lowerDay: "2026-10-21")
    }
    private var fiveNights: [DailyMetric] {
        [("2026-11-10", 100.0), ("2026-11-11", 40), ("2026-11-12", 120), ("2026-11-13", 60), ("2026-11-14", 80)]
            .map { night($0.0, deep: $0.1) }
    }

    func testFiveNightsGiveTheMiddleHalfOfEachShare() throws {
        let typical = build(fiveNights)
        // Deep sleep of 40, 60, 80, 100 and 120 min in 480 in bed: the middle half runs from 60 to 100.
        let deep = try XCTUnwrap(typical.shares[.deep])
        XCTAssertEqual(deep.lowerBound, 60 / 480, accuracy: 1e-9)
        XCTAssertEqual(deep.upperBound, 100 / 480, accuracy: 1e-9)
        XCTAssertEqual(try XCTUnwrap(typical.shares[.awake]).lowerBound, 0.1, accuracy: 1e-9)
        XCTAssertEqual(try XCTUnwrap(typical.shares[.rem]).upperBound, 90 / 480, accuracy: 1e-9)
        XCTAssertEqual(try XCTUnwrap(typical.restorativeMinutes), 170, accuracy: 1e-9, "mean of deep + REM")
    }

    func testFourNightsGiveNothing() {
        XCTAssertEqual(build(Array(fiveNights.prefix(4))), .none)
        XCTAssertEqual(build([]), .none)
    }

    /// Only nights before this one, inside the window, with every stage recorded.
    func testNightsThatDoNotCountAreLeftOut() {
        let others = [
            night("2026-11-20", deep: 200),                      // the night on screen
            night("2026-11-21", deep: 200),                      // a later one
            night("2026-10-20", deep: 200),                      // before the window
            night("2026-11-15", deep: nil, light: 300),          // no deep sleep recorded
            night("2026-11-16", deep: 200, rem: nil),            // no REM recorded
            night("2026-11-17", deep: 200, efficiency: nil),     // time in bed unknown
            night("2026-11-18", deep: 200, efficiency: 0),
        ]
        XCTAssertEqual(build(fiveNights + others).shares, build(fiveNights).shares)
        XCTAssertEqual(build(Array(fiveNights.prefix(4)) + others).shares, [:])
    }

    /// Some imports store efficiency as a percentage.
    func testEfficiencyAsAPercentageMeansTheSame() throws {
        let percent = fiveNights.map { night($0.day, deep: $0.deepMin, efficiency: 90) }
        XCTAssertEqual(try XCTUnwrap(build(percent).shares[.deep]).upperBound,
                       try XCTUnwrap(build(fiveNights).shares[.deep]).upperBound, accuracy: 1e-9)
    }
}
