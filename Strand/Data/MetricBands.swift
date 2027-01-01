import Foundation

/// WHOOP's bands for a day's score, and which one a figure falls in. Each sleep figure has its own limits: 80 % is an
/// optimal consistency but only a sufficient efficiency. A figure is judged as it is written on screen, so a label
/// never contradicts the number beside it.
struct MetricBands: Equatable {
    enum Band: Equatable { case optimal, sufficient, poor, green, yellow, red, allOut, strenuous, moderate, light }

    struct Step: Equatable {
        let band: Band
        /// The smallest figure of the band, counted in the last digit shown (181 for 18.1). Nil for the lowest band.
        let from: Int?
    }

    /// The highest band first.
    let steps: [Step]
    /// Digits shown after the decimal separator.
    let decimals: Int
    /// From the stored figure to the one shown.
    private let factor: Double

    /// Nil for a figure WHOOP does not sort into bands. `effortScale` is the one the user sees effort on.
    static func of(_ metric: String, effortScale: EffortScale) -> MetricBands? {
        func sleep(_ optimal: Int, _ sufficient: Int) -> MetricBands {
            MetricBands(steps: [Step(band: .optimal, from: optimal), Step(band: .sufficient, from: sufficient),
                                Step(band: .poor, from: nil)], decimals: 0, factor: 1)
        }
        /// "Above 18.0, 14.0 and 10.0", so from the next figure up.
        func effort(_ limits: [Int], decimals: Int, factor: Double) -> MetricBands {
            MetricBands(steps: [Step(band: .allOut, from: limits[0]), Step(band: .strenuous, from: limits[1]),
                                Step(band: .moderate, from: limits[2]), Step(band: .light, from: nil)],
                        decimals: decimals, factor: factor)
        }
        switch metric {
        case "sleep_consistency": return sleep(80, 70)
        case "sleep_efficiency": return sleep(90, 80)
        case "sleep_performance", "hours_vs_needed_pct": return sleep(85, 70)
        case "recovery":
            return MetricBands(steps: [Step(band: .green, from: 67), Step(band: .yellow, from: 34), Step(band: .red, from: nil)],
                               decimals: 0, factor: 1)
        case "strain":
            return effortScale == .whoop ? effort([181, 141, 101], decimals: 1, factor: UnitFormatter.effortScaleFactor)
                                         : effort([86, 67, 48], decimals: 0, factor: 1)
        default: return nil
        }
    }

    /// The band of a stored figure, nil when it is not a number.
    func band(for value: Double) -> Band? { index(of: value).map { steps[$0].band } }

    /// Days in each band, in the order of `steps`.
    func counts(_ values: [Double]) -> [Int] {
        var counts = steps.map { _ in 0 }
        for value in values { if let index = index(of: value) { counts[index] += 1 } }
        return counts
    }

    /// The lowest and highest figure shown in a band; nil at the open ends.
    func range(_ index: Int) -> (low: Double?, high: Double?) {
        let unit = pow(10, Double(decimals))
        return (steps[index].from.map { Double($0) / unit },
                index == 0 ? nil : steps[index - 1].from.map { Double($0 - 1) / unit })
    }

    private func index(of value: Double) -> Int? {
        // Half to even, like the formatter that writes the number.
        let digits = (value * factor * pow(10, Double(decimals))).rounded(.toNearestOrEven)
        guard let shown = Int(exactly: digits) else { return nil }
        return steps.firstIndex { step in step.from.map { shown >= $0 } ?? true }
    }
}
