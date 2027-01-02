import XCTest
@testable import Strand

/// Which band a day's figure falls in, by WHOOP's own limits, and how many days fall in each.
final class MetricBandsTests: XCTestCase {
    private func band(_ key: String, _ value: Double, _ scale: EffortScale = .whoop) -> MetricBands.Band? {
        MetricBands.of(key, effortScale: scale)?.band(for: value)
    }
    /// The stored 0–100 effort behind a figure on WHOOP's 0–21 scale.
    private func stored(_ shown: Double) -> Double { shown / UnitFormatter.effortScaleFactor }

    func testConsistencyAndEfficiencyHaveTheirOwnLimits() {
        XCTAssertEqual([79.6, 79.4, 69.6, 69.4].map { band("sleep_consistency", $0) }, [.optimal, .sufficient, .sufficient, .poor])
        XCTAssertEqual([89.6, 89.4, 79.6, 79.4].map { band("sleep_efficiency", $0) }, [.optimal, .sufficient, .sufficient, .poor])
    }

    func testPerformanceAndHoursKeepTheirs() {
        for key in ["sleep_performance", "hours_vs_needed_pct"] {
            XCTAssertEqual([104, 84.6, 84.4, 69.6, 69.4].map { band(key, $0) }, [.optimal, .optimal, .sufficient, .sufficient, .poor], key)
        }
    }

    func testRecovery() {
        XCTAssertEqual([66.6, 66.4, 33.6, 33.4].map { band("recovery", $0) }, [.green, .yellow, .yellow, .red])
    }

    /// WHOOP's limits are "above 18.0", "above 14.0" and "above 10.0", on the one decimal it shows.
    func testEffortOnWhoopsScale() {
        XCTAssertEqual([18.06, 18.04, 14.06, 14.04, 10.06, 10.04, 0].map { band("strain", stored($0)) },
                       [.allOut, .strenuous, .strenuous, .moderate, .moderate, .light, .light])
    }

    /// The same limits for a user who kept the 0–100 scale: 18.0, 14.0 and 10.0 of 21 fall at 85.7, 66.7 and 47.6.
    func testEffortOnTheHundredScale() {
        XCTAssertEqual([85.6, 85.4, 66.6, 66.4, 47.6, 47.4].map { band("strain", $0, .hundred) },
                       [.allOut, .strenuous, .strenuous, .moderate, .moderate, .light])
    }

    func testOtherFiguresHaveNoBand() {
        for key in ["hrv", "rhr", "sleep_total_min", "steps", "stress", "skin_temp"] { XCTAssertNil(MetricBands.of(key, effortScale: .whoop), key) }
        XCTAssertNil(band("recovery", .nan))
    }

    /// A label beside a figure, or a count under a list of them, must fit the figure as it is written there.
    func testABandNeverContradictsTheNumberOnScreen() throws {
        for (key, scale) in [("sleep_consistency", EffortScale.whoop), ("sleep_efficiency", .whoop), ("sleep_performance", .whoop),
                             ("recovery", .whoop), ("strain", .whoop), ("strain", .hundred)] {
            let bands = try XCTUnwrap(MetricBands.of(key, effortScale: scale))
            for step in 0...20_000 {
                let value = Double(step) / 200                                        // every half unit and half tenth
                let onScreen = key == "strain" ? UnitFormatter.effortValue(value, scale: scale) : value
                let written = onScreen.formatted(.number.precision(.fractionLength(bands.decimals)).locale(Locale(identifier: "en_US_POSIX")))
                let number = try XCTUnwrap(Double(written))
                let index = try XCTUnwrap(bands.steps.firstIndex { $0.band == bands.band(for: value) })
                let range = bands.range(index)
                XCTAssertGreaterThanOrEqual(number, range.low ?? -1, "\(key) \(value) is written \(written)")
                XCTAssertLessThanOrEqual(number, range.high ?? 1_000, "\(key) \(value) is written \(written)")
            }
        }
    }

    /// What the card writes beside each band.
    func testRangesRunOnFromOneAnother() throws {
        let consistency = try XCTUnwrap(MetricBands.of("sleep_consistency", effortScale: .whoop))
        XCTAssertEqual((0..<3).map { consistency.range($0).low }, [80, 70, nil])
        XCTAssertEqual((0..<3).map { consistency.range($0).high }, [nil, 79, 69])
        let effort = try XCTUnwrap(MetricBands.of("strain", effortScale: .whoop))
        XCTAssertEqual((0..<4).map { effort.range($0).low }, [18.1, 14.1, 10.1, nil])
        XCTAssertEqual((0..<4).map { effort.range($0).high }, [nil, 18, 14, 10])
    }

    func testCountsAddUpToTheMeasuredDays() throws {
        let days: [Double] = [91, 85, 80, 79.6, 79.4, 72, 70, 55, 12, 100]
        let bands = try XCTUnwrap(MetricBands.of("sleep_consistency", effortScale: .whoop))
        XCTAssertEqual(bands.counts(days), [5, 3, 2])
        XCTAssertEqual(bands.counts(days).reduce(0, +), days.count)
        XCTAssertEqual(bands.counts([]), [0, 0, 0])
    }
}
