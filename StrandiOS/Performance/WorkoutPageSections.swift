#if os(iOS)
import SwiftUI
import StrandDesign
import StrandAnalytics
import WhoopStore

/// The user's own 30-day average beside a session's figure, and which way the session sits from it. Grey: a harder
/// session is neither good nor bad.
private struct WorkoutAverageTag: View {
    let value: Double?
    let average: Double
    let format: (Double) -> String

    var body: some View {
        let direction = PerformanceExperienceView.direction(value, average)
        HStack(spacing: NoopMetrics.spaceHalf) {
            if direction != 0 { PerformanceTrendArrow(direction: direction) }
            Text(format(average)).monospacedDigit()
        }
        .font(StrandFont.footnote).foregroundStyle(StrandPalette.textSecondary)
        .lineLimit(1).minimumScaleFactor(0.7)
        .padding(.horizontal, NoopMetrics.space1).padding(.vertical, NoopMetrics.spaceHalf)
        .background(StrandPalette.textPrimary.opacity(0.08), in: RoundedRectangle(cornerRadius: NoopMetrics.space1, style: .continuous))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(String(localized: "30-day avg. \(format(average))"))
    }
}

/// The two figures WHOOP opens a session with: its effort and, on foot, its steps.
struct WorkoutHeadline: View {
    struct Steps: Equatable {
        let count: Int
        /// Where the count comes from when it is not the strap ("phone").
        var source: String? = nil
        /// Of earlier sessions counted the same way.
        var average: Double? = nil
    }

    let strain: Double?
    let strainAverage: Double?
    /// A sport on foot keeps its place before the count is read, or when there is none.
    let showsSteps: Bool
    let steps: Steps?
    /// The whole day's effort, this session included.
    let dailyEffort: Double?

    var body: some View {
        if strain != nil || showsSteps || dailyEffort != nil {
            VStack(alignment: .leading, spacing: NoopMetrics.space2) {
                HStack(alignment: .top, spacing: NoopMetrics.space6) {
                    if let strain {
                        figure(PerformanceFormat.effort(strain), title: String(localized: "Activity strain"),
                               color: PerformanceDesign.effort) {
                            if let strainAverage {
                                WorkoutAverageTag(value: strain, average: strainAverage) { PerformanceFormat.effort($0) }
                            }
                        }
                    }
                    if showsSteps {
                        figure(PerformanceFormat.number(steps.map { Double($0.count) }),
                               title: [String(localized: "Activity steps"), steps?.source].compactMap { $0 }.joined(separator: " · "),
                               color: StrandPalette.textPrimary) {
                            if let steps, let average = steps.average {
                                WorkoutAverageTag(value: Double(steps.count), average: average) { PerformanceFormat.number($0) }
                            }
                        }
                    }
                }
                if let dailyEffort {
                    Text(String(localized: "Recorded daily effort \(PerformanceFormat.effort(dailyEffort))"))
                        .font(StrandFont.footnote).foregroundStyle(StrandPalette.textSecondary)
                }
            }
        }
    }

    private func figure<Tag: View>(_ value: String, title: String, color: Color, @ViewBuilder tag: () -> Tag) -> some View {
        VStack(alignment: .leading, spacing: NoopMetrics.spaceHalf) {
            HStack(alignment: .center, spacing: NoopMetrics.space2) {
                Text(value).font(StrandFont.rounded(36)).foregroundStyle(color).lineLimit(1).minimumScaleFactor(0.6)
                tag()
            }
            Text(title).font(StrandFont.overline).tracking(PerformanceDesign.labelTracking).textCase(.uppercase)
                .foregroundStyle(StrandPalette.textSecondary).fixedSize(horizontal: false, vertical: true)
        }
        .accessibilityElement(children: .combine)
    }
}

/// Heart-rate zones from 5 down to 0, each with its share of the session on the hatched bar the sleep stages use.
struct WorkoutZoneRows: View {
    let shares: [WorkoutZoneShare]
    /// The limits the time was counted with. Nil for a WHOOP import, which does not say which ones it used.
    let zones: HRZoneSet?
    let durationS: Double
    /// Minutes, as precisely as they are known.
    let time: (Double) -> String

    /// Whole numbers that add up to 100 for what the strap counted, and WHOOP's own for an import.
    private var percentages: [Int] {
        let own = shares.map { Int(($0.fraction * 100).rounded()) }
        return zones == nil ? own : StagePercentages.wholePercentages(shares.map(\.minutes)) ?? own
    }

    var body: some View {
        if !shares.isEmpty {
            let percentages = percentages
            PerformancePanel {
                VStack(alignment: .leading, spacing: NoopMetrics.space4) {
                    HStack(spacing: NoopMetrics.space2) {
                        Text("HR Zones")
                        Spacer()
                        if durationS > 0 {
                            Text("Duration")
                            Text(PerformanceFormat.elapsed(durationS)).font(StrandFont.headline).monospacedDigit()
                                .foregroundStyle(StrandPalette.textPrimary)
                        }
                    }
                    .font(StrandFont.overline).textCase(.uppercase).foregroundStyle(StrandPalette.textSecondary)
                    ForEach(Array(shares.enumerated()), id: \.element.id) { index, share in
                        row(share, percent: percentages[index])
                    }
                    Text(zones == nil ? "WHOOP's imported per-zone split for this session."
                                      : "Percentages are based on all recorded heart-rate time, zone 0 included.")
                        .font(StrandFont.footnote).foregroundStyle(StrandPalette.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }

    /// A zone the session never reached is dimmed, and has no bar.
    private func row(_ share: WorkoutZoneShare, percent: Int) -> some View {
        let reached = share.minutes > 0
        let color = share.zone == 0 ? StrandPalette.textPrimary : StrandPalette.hrZoneColor(share.zone)
        return VStack(alignment: .leading, spacing: NoopMetrics.space2) {
            HStack(alignment: .firstTextBaseline, spacing: NoopMetrics.space2) {
                Text("Zone \(share.zone)")
                    .font(StrandFont.overline).tracking(PerformanceDesign.labelTracking).textCase(.uppercase)
                if let limits = limits(share.zone) {
                    Text(limits).font(StrandFont.footnote).foregroundStyle(StrandPalette.textSecondary)
                }
                Text(Double(percent) / 100, format: .percent).font(StrandFont.footnote).foregroundStyle(color)
                Spacer(minLength: NoopMetrics.space2)
                Text(time(share.minutes)).font(StrandFont.headline)
            }
            .monospacedDigit().lineLimit(1).minimumScaleFactor(0.7)
            if reached { PerformanceShareBar(fraction: share.fraction, color: color) }
        }
        .foregroundStyle(StrandPalette.textPrimary)
        .opacity(reached ? 1 : 0.45)
        .accessibilityElement(children: .combine)
    }

    private func limits(_ zone: Int) -> String? {
        func lowest(_ number: Int) -> Int? {
            zones?.zones.first { $0.number == number }.map { Int($0.lower.rounded(.up)) }
        }
        if zone == 0 { return lowest(1).map { String(localized: "<\($0) bpm") } }
        guard let lower = lowest(zone) else { return nil }
        guard let next = lowest(zone + 1) else { return String(localized: "≥\(lower) bpm") }
        return String(localized: "\(lower)–\(next - 1) bpm")
    }
}

/// What else the session measured, each figure against the user's own average for this sport.
struct WorkoutKeyStatistics: View {
    let row: WorkoutRow
    let durationS: Double
    let comparison: WorkoutComparison?
    let distanceSystem: UnitSystem

    var body: some View {
        VStack(alignment: .leading, spacing: NoopMetrics.space3) {
            HStack(alignment: .firstTextBaseline) {
                Text("Key statistics").foregroundStyle(StrandPalette.textPrimary)
                Spacer()
                if comparison != nil { Text("vs. 30-day average").foregroundStyle(StrandPalette.textSecondary) }
            }
            .font(StrandFont.overline).tracking(PerformanceDesign.labelTracking).textCase(.uppercase)
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 150), spacing: NoopMetrics.space3)],
                      alignment: .leading, spacing: NoopMetrics.space3) {
                tile(String(localized: "Calories"), symbol: "flame", value: row.energyKcal,
                     average: comparison?.energyKcal, unit: "kcal") { PerformanceFormat.number($0) }
                tile(String(localized: "Avg HR"), symbol: "heart", value: row.avgHr.map(Double.init),
                     average: comparison?.avgHr, unit: "bpm") { PerformanceFormat.number($0) }
                tile(String(localized: "Max HR"), symbol: "heart.fill", value: row.maxHr.map(Double.init),
                     average: comparison?.maxHr, unit: "bpm") { PerformanceFormat.number($0) }
                tile(String(localized: "Duration"), symbol: "timer", value: durationS > 0 ? durationS : nil,
                     average: comparison?.durationS) { PerformanceFormat.elapsed($0) }
                if let distance = row.distanceM, distance > 0 {
                    tile(String(localized: "Distance"), symbol: "point.topleft.down.curvedto.point.bottomright.up",
                         value: distance, average: comparison?.distanceM) {
                        UnitFormatter.distanceFromMeters($0, system: distanceSystem)
                    }
                }
            }
            if let comparison {
                Text("Compared with your \(comparison.sessions) sessions of this sport in the 30 days before.")
                    .font(StrandFont.footnote).foregroundStyle(StrandPalette.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func tile(_ title: String, symbol: String, value: Double?, average: Double?, unit: String = "",
                      number: @escaping (Double) -> String) -> some View {
        PerformancePanel {
            VStack(alignment: .leading, spacing: NoopMetrics.space2) {
                Label(title, systemImage: symbol)
                    .font(StrandFont.overline).tracking(PerformanceDesign.labelTracking).textCase(.uppercase)
                    .foregroundStyle(StrandPalette.textSecondary)
                HStack(alignment: .firstTextBaseline, spacing: NoopMetrics.space1) {
                    Text(value.map(number) ?? "—").font(StrandFont.title1).monospacedDigit()
                    if value != nil, !unit.isEmpty {
                        Text(verbatim: unit).font(StrandFont.subhead).foregroundStyle(StrandPalette.textSecondary)
                    }
                }
                if let average {
                    WorkoutAverageTag(value: value, average: average) { number($0) + (unit.isEmpty ? "" : " " + unit) }
                }
            }
            .lineLimit(1).minimumScaleFactor(0.6)
            .frame(maxHeight: .infinity, alignment: .top)
        }
        .accessibilityElement(children: .combine)
    }
}
#endif
