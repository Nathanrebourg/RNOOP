import XCTest
@testable import Strand

/// What the Trend page states about one metric over one period: from real daily readings only, a gap staying a gap.
@MainActor
final class TrendSummaryTests: XCTestCase {
    private func context(_ window: Int, day: String = "2026-11-30") -> PerformanceContext {
        PerformanceContext(day: day, domain: .trend, metric: "hrv", windowDays: window)!
    }
    /// One reading per offset counted back from `day` (0 is that day itself), oldest first.
    private func readings(_ values: [Int: Double], day: String = "2026-11-30") -> [ResolvedMetricPoint] {
        let anchor = context(7, day: day)
        return values.keys.sorted(by: >).map {
            ResolvedMetricPoint(day: anchor.shiftedDay(by: -$0), value: values[$0]!, source: "my-whoop", sourceKey: "hrv")
        }
    }
    private func constant(_ value: Double, _ offsets: ClosedRange<Int>) -> [Int: Double] {
        Dictionary(uniqueKeysWithValues: offsets.map { ($0, value) })
    }

    // MARK: - average and change

    func testAverageAndChangeAgainstTheEquallyLongPeriodBefore() {
        let summary = TrendSummary.build(readings: readings(constant(55, 0...6).merging(constant(50, 7...13)) { a, _ in a }),
                                         context: context(7))
        XCTAssertEqual(summary.average, 55)
        XCTAssertEqual(summary.previousAverage, 50)
        XCTAssertEqual(summary.changePercent, 10)
        XCTAssertEqual(summary.points.count, 7)
    }

    /// A percentage of zero does not exist, and one lone day is not a period.
    func testNoPercentageWithoutAComparablePeriod() {
        let zero = TrendSummary.build(readings: readings(constant(5, 0...6).merging(constant(0, 7...13)) { a, _ in a }),
                                      context: context(7))
        XCTAssertEqual(zero.previousAverage, 0)
        XCTAssertNil(zero.changePercent)
        let lone = TrendSummary.build(readings: readings(constant(5, 0...6).merging([9: 4]) { a, _ in a }), context: context(7))
        XCTAssertNil(lone.previousAverage)
        XCTAssertNil(lone.changePercent)
        XCTAssertEqual(TrendSummary.build(readings: [], context: context(7)).average, nil)
    }

    // MARK: - typical range

    /// The range comes from the 30 days BEFORE the week on screen. A week judged against a range it is part of
    /// would mostly be compared with itself.
    func testTypicalRangeLeavesThePeriodOnScreenOut() throws {
        var values = constant(90, 0...6)
        for offset in 7...36 { values[offset] = offset.isMultiple(of: 2) ? 48 : 52 }
        values[37] = 500                                   // the day before the 30: does not count
        let summary = TrendSummary.build(readings: readings(values), context: context(7))
        let range = try XCTUnwrap(summary.typicalRange)
        let sd = (30.0 * 4 / 29).squareRoot()              // fifteen 48s and fifteen 52s around 50
        XCTAssertEqual(range.lowerBound, 50 - sd, accuracy: 1e-9)
        XCTAssertEqual(range.upperBound, 50 + sd, accuracy: 1e-9)
        XCTAssertEqual(summary.typicalDays, 30)
        XCTAssertEqual(summary.position, .above)
    }

    func testPositionAgainstTheTypicalRange() {
        func position(_ week: Double) -> TrendSummary.Position? {
            var values = constant(week, 0...6)
            for offset in 7...36 { values[offset] = offset.isMultiple(of: 2) ? 48 : 52 }
            return TrendSummary.build(readings: readings(values), context: context(7)).position
        }
        XCTAssertEqual(position(50), .within)
        XCTAssertEqual(position(45), .below)
        XCTAssertEqual(position(55), .above)
    }

    func testFewerThanFiveEarlierDaysGiveNoRange() {
        let four = constant(50, 0...6).merging([8: 48, 12: 52, 20: 47, 30: 51]) { a, _ in a }
        let summary = TrendSummary.build(readings: readings(four), context: context(7))
        XCTAssertNil(summary.typicalRange)
        XCTAssertNil(summary.position)
    }

    // MARK: - gaps

    func testAMissingDaySplitsTheLineInsteadOfBeingDrawnThrough() {
        let summary = TrendSummary.build(readings: readings([6: 1, 5: 2, 3: 3, 2: .nan, 1: 4, 0: 5]), context: context(7))
        XCTAssertEqual(summary.points.map(\.value), [1, 2, 3, 4, 5])
        XCTAssertEqual(summary.points.map(\.segment), [0, 0, 1, 2, 2])
    }

    /// The clocks change on 25 October: that day is 25 hours long and still only one day after the 24th.
    func testAClockChangeIsNotAGap() {
        let summary = TrendSummary.build(readings: readings(constant(1, 0...6), day: "2026-10-28"),
                                         context: context(7, day: "2026-10-28"))
        XCTAssertEqual(Set(summary.points.map(\.segment)), [0])
    }

    // MARK: - six months

    func testSixMonthsCarryMonthlyAveragesAndTheirChange() {
        // November (0...29 back from the 30th) at 60, October (30...60) at 50, only two days in September.
        let values = constant(60, 0...29).merging(constant(50, 30...60)) { a, _ in a }.merging([62: 99, 63: 99]) { a, _ in a }
        let summary = TrendSummary.build(readings: readings(values), context: context(180))
        XCTAssertEqual(summary.months.map(\.id), ["2026-10", "2026-11"], "two days do not make a month")
        XCTAssertEqual(summary.months.map(\.average), [50, 60])
        XCTAssertEqual(summary.months.map(\.changePercent), [nil, 20])
        XCTAssertNil(summary.typicalRange, "six months are compared with the six before, not with a band")
        XCTAssertTrue(TrendSummary.build(readings: readings(values), context: context(30)).months.isEmpty)
    }

    /// A month with no usable data in between: the next one has nothing to be compared with.
    func testAMissingMonthBreaksTheComparison() {
        let values = constant(60, 0...29).merging(constant(40, 61...90)) { a, _ in a }
        let summary = TrendSummary.build(readings: readings(values), context: context(180))
        XCTAssertEqual(summary.months.map(\.id), ["2026-09", "2026-11"])
        XCTAssertEqual(summary.months.map(\.changePercent), [nil, nil])
    }

    // MARK: - the axis

    private func midnight(_ day: String) -> Date { Calendar.current.startOfDay(for: PerformanceSnapshotModel.localNoon(day)!) }

    /// Each bar covers its day from midnight to midnight. From noon to noon, half of the first and last ones was cut.
    func testTheAxisHoldsWholeDays() throws {
        for window in [7, 30, 180] {                      // the clocks change on 25 October, inside all three
            let axis = try XCTUnwrap(TrendAxis.build(context: context(window, day: "2026-10-28")))
            XCTAssertEqual(axis.start, midnight(context(window, day: "2026-10-28").lowerBound))
            XCTAssertEqual(axis.end, midnight("2026-10-29"))
            XCTAssertTrue(axis.labels.allSatisfy { $0 > axis.start && $0 < axis.end })
        }
    }

    func testLabelsSitUnderTheirDay() throws {
        let noon = PerformanceSnapshotModel.localNoon
        XCTAssertEqual(try XCTUnwrap(TrendAxis.build(context: context(7, day: "2026-10-28"))).labels,
                       ["2026-10-22", "2026-10-23", "2026-10-24", "2026-10-25", "2026-10-26", "2026-10-27", "2026-10-28"].map(noon))
        XCTAssertEqual(try XCTUnwrap(TrendAxis.build(context: context(30))).labels,
                       ["2026-11-02", "2026-11-09", "2026-11-16", "2026-11-23", "2026-11-30"].map(noon), "the newest day is always named")
    }

    /// 180 days to 8 December start on 12 June: both end months are cut, and only June keeps room for its name.
    func testSixMonthsAreNamedOncePerMonthWithRoom() throws {
        let labels = try XCTUnwrap(TrendAxis.build(context: context(180, day: "2026-12-08"))).labels
        XCTAssertEqual(labels.map { Calendar.current.component(.month, from: $0) }, [6, 7, 8, 9, 10, 11])
        XCTAssertEqual(Calendar.current.component(.day, from: labels[1]), 16, "in the middle of July")
    }

    // MARK: - monthly figures

    private func months(_ values: [Int: Double], day: String) -> ([TrendSummary.Month], TrendAxis) {
        (TrendSummary.build(readings: readings(values, day: day), context: context(180, day: day)).months,
         TrendAxis.build(context: context(180, day: day))!)
    }

    func testFullMonthsCarryTheirFigures() {
        let (all, axis) = months(constant(50, 0...179), day: "2026-11-30")
        XCTAssertEqual(all.count, 6)
        XCTAssertEqual(axis.monthsWithRoom(all, days: all.map { _ in 24 }), Set(all.map(\.id)))
    }

    /// Five days into December its line is a few points wide: the text would sit on November's.
    func testAMonthJustStartedGivesWayToTheFullOneBesideIt() {
        let (all, axis) = months(constant(50, 0...179), day: "2026-12-05")
        XCTAssertEqual(all.last?.id, "2026-12")
        let wide = axis.monthsWithRoom(all, days: all.map { _ in 24 })
        XCTAssertFalse(wide.contains("2026-12"))
        XCTAssertTrue(wide.isSuperset(of: ["2026-07", "2026-08", "2026-09", "2026-10", "2026-11"]))
        XCTAssertTrue(axis.monthsWithRoom(all, days: all.map { _ in 8 }).contains("2026-12"), "a short figure still fits")
    }

    /// Ten days into December the text would reach past the right edge. Kept inside, it lands on November's.
    func testTextKeptInsideTheChartCountsWhereItLands() {
        let (all, axis) = months(constant(50, 0...179), day: "2026-12-10")
        XCTAssertFalse(axis.monthsWithRoom(all, days: all.map { _ in 19 }).contains("2026-12"))
        XCTAssertTrue(axis.monthsWithRoom(all, days: all.map { _ in 14 }).contains("2026-12"))
    }

    /// Ten measured days in October and nothing beside them: there is room to write.
    func testALoneShortMonthKeepsItsFigures() {
        let (all, axis) = months(constant(50, 60...70), day: "2026-12-31")
        XCTAssertEqual(axis.monthsWithRoom(all, days: all.map { _ in 24 }), Set(all.map(\.id)))
        XCTAssertEqual(all.count, 1)
    }

    // MARK: - good or bad

    func testAChangeIsGoodOrBadOnlyWhenTheMetricSaysSo() {
        XCTAssertEqual(TrendSummary.isFavorable(change: 5, higherIsBetter: true), true)
        XCTAssertEqual(TrendSummary.isFavorable(change: -5, higherIsBetter: true), false)
        XCTAssertEqual(TrendSummary.isFavorable(change: -5, higherIsBetter: false), true)
        XCTAssertNil(TrendSummary.isFavorable(change: 5, higherIsBetter: nil))
        XCTAssertNil(TrendSummary.isFavorable(change: 0, higherIsBetter: true))
    }
}
