import Foundation

/// Everything the Trend page states about one metric over one period, worked out once per load from the user's real
/// daily readings. Missing days stay missing: they split the line, and no figure is filled in for them.
struct TrendSummary: Equatable {
    struct Point: Identifiable, Equatable {
        let day: String
        /// Local noon, so a point sits in the middle of its day on a time axis.
        let date: Date
        let value: Double
        /// Changes after every missing day; points of two segments are never joined.
        let segment: Int
        var id: String { day }
    }

    /// One calendar month of a six-month view, from its first to its last measured day.
    struct Month: Identifiable, Equatable {
        /// "yyyy-MM".
        let id: String
        let start: Date
        let end: Date
        let average: Double
        /// Against the month just before, nil when that one has no average.
        let changePercent: Int?
    }

    enum Position: Equatable { case below, within, above }

    /// Below this many days a month's average would mostly describe those days.
    static let minimumMonthDays = 5
    static let minimumTypicalDays = 5
    /// The longest period judged against a typical range; longer ones are compared with the period before.
    static let longestTypicalWindow = 31

    let points: [Point]
    let average: Double?
    /// Mean of the equally long period just before, from two real days or more.
    let previousAverage: Double?
    let changePercent: Int?
    /// Mean ± one standard deviation over the `typicalDays` days BEFORE the period on screen, which is left out of
    /// it: a week judged against a range it belongs to is mostly compared with itself.
    let typicalRange: ClosedRange<Double>?
    let typicalDays: Int
    let position: Position?
    let months: [Month]

    /// How many days before the period its typical range looks at.
    static func typicalSpan(windowDays: Int) -> Int { max(windowDays, 30) }

    /// The first day a period needs: its own days, the period it is compared with, and its typical range.
    static func firstDay(for context: PerformanceContext) -> String {
        let window = context.windowDays
        return context.shiftedDay(by: 1 - max(2 * window, window + typicalSpan(windowDays: window)))
    }

    static func build(readings: [ResolvedMetricPoint], context: PerformanceContext) -> TrendSummary {
        let window = context.windowDays
        let real = readings.filter { $0.value.isFinite }
        let points = visiblePoints(real, context: context)
        let average = PerformanceContext.mean(points.map(\.value))

        func values(from first: Int, to last: Int) -> [Double] {
            let lower = context.shiftedDay(by: first), upper = context.shiftedDay(by: last)
            return real.filter { $0.day >= lower && $0.day <= upper }.map(\.value)
        }
        let before = values(from: 1 - 2 * window, to: -window)
        let previousAverage = before.count >= 2 ? PerformanceContext.mean(before) : nil

        let span = typicalSpan(windowDays: window)
        let typical = window <= longestTypicalWindow ? spread(values(from: 1 - window - span, to: -window)) : nil
        var position: Position?
        if let average, let typical {
            position = average < typical.lowerBound ? .below : average > typical.upperBound ? .above : .within
        }
        return TrendSummary(points: points, average: average, previousAverage: previousAverage,
                            changePercent: percentChange(average, from: previousAverage),
                            typicalRange: typical, typicalDays: span, position: position,
                            months: window > longestTypicalWindow ? months(points) : [])
    }

    /// True or false only when the metric says which way is better, and only for a real change.
    static func isFavorable(change: Int, higherIsBetter: Bool?) -> Bool? {
        guard change != 0, let higherIsBetter else { return nil }
        return (change > 0) == higherIsBetter
    }

    private static func visiblePoints(_ readings: [ResolvedMetricPoint], context: PerformanceContext) -> [Point] {
        var segment = 0
        var previous: Date?
        return readings.compactMap { reading in
            // Day keys compare in UTC, where every day is 24 hours: a clock change is not a missing day.
            guard context.contains(reading.day), let utc = PerformanceContext.date(reading.day),
                  let noon = PerformanceSnapshotModel.localNoon(reading.day) else { return nil }
            if let previous, utc.timeIntervalSince(previous) > 86_400 { segment += 1 }
            previous = utc
            return Point(day: reading.day, date: noon, value: reading.value, segment: segment)
        }
    }

    private static func spread(_ values: [Double]) -> ClosedRange<Double>? {
        guard values.count >= minimumTypicalDays, let mean = PerformanceContext.mean(values) else { return nil }
        let variance = values.reduce(0) { $0 + ($1 - mean) * ($1 - mean) } / Double(values.count - 1)
        let deviation = variance.squareRoot()
        guard deviation.isFinite, deviation > 0 else { return nil }
        return (mean - deviation)...(mean + deviation)
    }

    /// Nil when there is nothing to compare with, or when the earlier figure is zero.
    private static func percentChange(_ value: Double?, from earlier: Double?) -> Int? {
        guard let value, let earlier, earlier != 0 else { return nil }
        let change = ((value - earlier) / abs(earlier) * 100).rounded()
        return abs(change) < 100_000 ? Int(change) : nil
    }

    private static func months(_ points: [Point]) -> [Month] {
        let groups = Dictionary(grouping: points) { String($0.day.prefix(7)) }
        var result: [Month] = []
        for key in groups.keys.sorted() {
            guard let days = groups[key], days.count >= minimumMonthDays, let first = days.first, let last = days.last,
                  let average = PerformanceContext.mean(days.map(\.value)) else { continue }
            let previous = result.last.flatMap { follows(key, $0.id) ? $0.average : nil }
            result.append(Month(id: key, start: first.date, end: last.date, average: average,
                                changePercent: percentChange(average, from: previous)))
        }
        return result
    }

    /// Whether "yyyy-MM" `month` comes right after `earlier`.
    private static func follows(_ month: String, _ earlier: String) -> Bool {
        func index(_ key: String) -> Int? {
            let parts = key.split(separator: "-").compactMap { Int($0) }
            return parts.count == 2 ? parts[0] * 12 + parts[1] : nil
        }
        guard let now = index(month), let before = index(earlier) else { return false }
        return now == before + 1
    }
}
