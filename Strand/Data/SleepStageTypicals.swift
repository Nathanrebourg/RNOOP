import Foundation
import StrandDesign
import WhoopStore

/// What a usual night looks like for this user: the middle half (25th to 75th percentile) of each stage's share of
/// the time in bed, over the nights before the one on screen. Below five usable nights there is no range: one or
/// two nights are not a habit, and a band drawn from them would read as one.
struct SleepStageTypicals: Equatable {
    static let minimumNights = 5
    static let none = SleepStageTypicals(shares: [:], restorativeMinutes: nil)

    /// Shares of the time in bed, 0…1.
    let shares: [SleepStage: ClosedRange<Double>]
    /// Mean deep + REM minutes per night.
    let restorativeMinutes: Double?

    /// `wakeDay` is the night on screen, left out of its own comparison; `lowerDay` the first day that counts.
    static func build(days: [DailyMetric], wakeDay: String, lowerDay: String) -> SleepStageTypicals {
        let nights = days.filter { $0.day >= lowerDay && $0.day < wakeDay }
        var shares: [SleepStage: ClosedRange<Double>] = [:]
        for stage in SleepStage.allCases {
            shares[stage] = middleHalf(nights.compactMap { share(stage, of: $0) })
        }
        let restorative = nights.compactMap { night -> Double? in
            guard let deep = night.deepMin, let rem = night.remMin, deep >= 0, rem >= 0 else { return nil }
            let total = deep + rem
            return total.isFinite ? total : nil
        }
        return SleepStageTypicals(
            shares: shares,
            restorativeMinutes: restorative.count >= minimumNights
                ? restorative.reduce(0, +) / Double(restorative.count) : nil)
    }

    /// One stage's share of the time in bed. The stored stages cover the time ASLEEP, so efficiency brings them
    /// back to the time in bed, which is what the percentages on screen are shares of.
    static func share(_ stage: SleepStage, of night: DailyMetric) -> Double? {
        guard let deep = night.deepMin, let rem = night.remMin, let light = night.lightMin,
              let efficiency = night.efficiency, efficiency.isFinite, efficiency > 0 else { return nil }
        let fraction = efficiency > 1 ? efficiency / 100 : efficiency
        let asleep = deep + rem + light
        guard fraction <= 1, asleep.isFinite, asleep > 0, min(deep, min(rem, light)) >= 0 else { return nil }
        switch stage {
        case .awake: return 1 - fraction
        case .light: return light / asleep * fraction
        case .deep: return deep / asleep * fraction
        case .rem: return rem / asleep * fraction
        }
    }

    private static func middleHalf(_ values: [Double]) -> ClosedRange<Double>? {
        guard values.count >= minimumNights else { return nil }
        let sorted = values.sorted()
        func percentile(_ p: Double) -> Double {
            let position = p * Double(sorted.count - 1)
            let low = Int(position.rounded(.down)), high = Int(position.rounded(.up))
            return sorted[low] + (sorted[high] - sorted[low]) * (position - Double(low))
        }
        return percentile(0.25)...percentile(0.75)
    }
}
