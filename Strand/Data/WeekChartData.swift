import Foundation

/// One figure over the seven days ending on a page's own day, ready to draw. A day without a measurement keeps its
/// place and stays empty: it neither shrinks the week nor becomes a zero.
struct WeekChartData: Equatable {
    struct Day: Identifiable, Equatable {
        /// "yyyy-MM-dd".
        let id: String
        /// Local noon.
        let date: Date
        /// The figure, or the parts it is stacked from. Empty when nothing was measured.
        let parts: [Double]
        var total: Double? { parts.isEmpty ? nil : parts.reduce(0, +) }
    }

    /// Always seven, oldest first.
    let days: [Day]
    /// What the bottom and the top of the chart stand for.
    private let scale: ClosedRange<Double>

    var isEmpty: Bool { days.allSatisfy { $0.parts.isEmpty } }

    /// Bars from zero, drawn against `full` (the top of a score's own scale) or the week's largest. A bar of several
    /// parts needs them all: with one missing, its total would be too low.
    static func bars(day: String, parts: [[String: Double]], full: Double? = nil) -> WeekChartData? {
        guard let days = week(day, parts: parts) else { return nil }
        let top = max(full ?? 0, days.compactMap(\.total).max() ?? 0)
        return WeekChartData(days: days, scale: 0...(top > 0 ? top : 1))
    }

    /// Points between the week's lowest and highest. A line shows the variation, so it does not start at zero.
    static func line(day: String, values: [String: Double]) -> WeekChartData? {
        guard let days = week(day, parts: [values]) else { return nil }
        let totals = days.compactMap(\.total)
        guard let low = totals.min(), let high = totals.max() else { return WeekChartData(days: days, scale: 0...1) }
        return WeekChartData(days: days, scale: low < high ? low...high : (low - 1)...(high + 1))
    }

    /// 0…1 of the chart's height.
    func height(_ value: Double) -> Double {
        min(1, max(0, (value - scale.lowerBound) / (scale.upperBound - scale.lowerBound)))
    }

    /// Whether the line only goes up from this day's point, which leaves the room under it free.
    func isLow(_ index: Int) -> Bool {
        guard let here = days[index].total else { return false }
        let beside = [index - 1, index + 1].filter(days.indices.contains).compactMap { days[$0].total }
        return beside.contains { $0 > here } && !beside.contains { $0 < here }
    }

    private static func week(_ day: String, parts: [[String: Double]]) -> [Day]? {
        guard let context = PerformanceContext(day: day, domain: .today) else { return nil }
        return (-6...0).compactMap { offset in
            let key = context.shiftedDay(by: offset)
            let found = parts.compactMap { PerformanceContext.finite($0[key]) }
            return PerformanceSnapshotModel.localNoon(key).map {
                Day(id: key, date: $0, parts: found.count == parts.count ? found : [])
            }
        }
    }
}
