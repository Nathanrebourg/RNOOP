import XCTest
@testable import Strand

/// A week is seven days, whatever was measured in it.
final class WeekChartDataTests: XCTestCase {
    private let day = "2026-10-28"      // the clocks changed on the 25th
    private let week = ["2026-10-22", "2026-10-23", "2026-10-24", "2026-10-25", "2026-10-26", "2026-10-27", "2026-10-28"]

    func testMissingDaysKeepTheirPlace() throws {
        let data = try XCTUnwrap(WeekChartData.bars(day: day, parts: [["2026-10-24": 50, "2026-10-26": 0, "2026-10-21": 99, "2026-10-29": 99, "2026-10-27": .nan]]))
        XCTAssertEqual(data.days.map(\.id), week)
        XCTAssertEqual(data.days.map(\.total), [nil, nil, 50, nil, 0, nil, nil], "zero is a measurement, a gap is not")
        XCTAssertEqual(data.days.map(\.date), week.map { PerformanceSnapshotModel.localNoon($0) })
        XCTAssertFalse(data.isEmpty)
        XCTAssertTrue(try XCTUnwrap(WeekChartData.bars(day: day, parts: [["2026-10-21": 99]])).isEmpty)
        XCTAssertNil(WeekChartData.bars(day: "yesterday", parts: [[:]]))
    }

    /// A score is drawn on its whole scale; a total is drawn against the week's largest.
    func testBarHeights() throws {
        let score = try XCTUnwrap(WeekChartData.bars(day: day, parts: [[day: 80]], full: 100))
        XCTAssertEqual(score.height(80), 0.8, accuracy: 1e-12)
        let over = try XCTUnwrap(WeekChartData.bars(day: day, parts: [[day: 125, week[0]: 50]], full: 100))
        XCTAssertEqual([over.height(125), over.height(50)], [1, 0.4], "more sleep than needed still fits")
        let steps = try XCTUnwrap(WeekChartData.bars(day: day, parts: [[day: 3_000, week[0]: 12_000]]))
        XCTAssertEqual([steps.height(3_000), steps.height(12_000)], [0.25, 1])
        XCTAssertEqual(try XCTUnwrap(WeekChartData.bars(day: day, parts: [[day: 0]])).height(0), 0)
    }

    /// Two zone groups make one bar. A day with only one of them would state a total that is too low.
    func testStackedPartsNeedEachOther() throws {
        let data = try XCTUnwrap(WeekChartData.bars(day: day, parts: [[day: 30, week[1]: 20], [day: 10]]))
        XCTAssertEqual(data.days.last?.parts, [30, 10])
        XCTAssertEqual(data.days.last?.total, 40)
        XCTAssertEqual(data.days[1].parts, [])
        XCTAssertEqual(data.height(40), 1)
    }

    /// A line shows the variation, not the distance from zero.
    func testLineHeights() throws {
        let data = try XCTUnwrap(WeekChartData.line(day: day, values: [week[0]: 50, week[3]: 55, day: 60]))
        XCTAssertEqual([data.height(50), data.height(55), data.height(60)], [0, 0.5, 1])
        let flat = try XCTUnwrap(WeekChartData.line(day: day, values: [week[0]: 52, day: 52]))
        XCTAssertEqual(flat.height(52), 0.5, "one value only, drawn in the middle")
    }

    /// The lines come down to a low point, so its figure goes under it. Everywhere else it goes over.
    func testLowPoints() throws {
        func lows(_ values: [Double?]) throws -> [Bool] {
            let known = Dictionary(uniqueKeysWithValues: zip(week, values).compactMap { day, value in value.map { (day, $0) } })
            let data = try XCTUnwrap(WeekChartData.line(day: day, values: known))
            return (0..<7).map(data.isLow)
        }
        XCTAssertEqual(try lows([48, 48, 44, 45, nil, 46, 43]), [false, false, true, false, false, false, true])
        XCTAssertEqual(try lows([44, 44, 48, 52, 52, 52, 52]), [false, true, false, false, false, false, false], "level on one side, up on the other")
        XCTAssertEqual(try lows([nil, 50, nil, nil, nil, nil, nil]), Array(repeating: false, count: 7), "nothing comes down to a lone point")
    }
}
