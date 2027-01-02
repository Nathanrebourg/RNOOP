#if os(iOS)
import SwiftUI
import StrandDesign

/// Factual summary of one day. Each line appears only when its own readings exist.
struct DailyOutlookCard: View {
    let day: String
    let isToday: Bool
    let sleep: Double?
    let sleepShare: Double?
    let recovery: Double?
    let recoveryBaseline: Double?
    let effort: Double?
    let fallback: String
    @AppStorage(NroopEffortTarget.storageKey) private var effortTargetsRaw = ""
    @AppStorage(UnitPrefs.effortScaleKey) private var effortPreference = EffortScale.whoop.rawValue

    private var lines: [String] {
        var result: [String] = []
        if let sleep = PerformanceContext.finite(sleep) {
            let duration = PerformanceFormat.duration(sleep)
            if let share = PerformanceContext.finite(sleepShare) {
                let percent = PerformanceFormat.number(share) + " %"
                result.append(String(localized: "You slept \(duration), \(percent) of your need."))
            } else {
                result.append(String(localized: "You slept \(duration)."))
            }
        }
        if let recovery = PerformanceContext.finite(recovery) {
            let value = PerformanceFormat.value("recovery", recovery)
            if let baseline = PerformanceContext.finite(recoveryBaseline), baseline != 0 {
                let average = PerformanceFormat.value("recovery", baseline)
                switch PerformanceExperienceView.direction(recovery, baseline) {
                case 1:
                    result.append(String(localized: "Recovery \(value), above your 30-day average (\(average))."))
                case -1:
                    result.append(String(localized: "Recovery \(value), below your 30-day average (\(average))."))
                default:
                    result.append(String(localized: "Recovery \(value), close to your 30-day average (\(average))."))
                }
            } else {
                result.append(String(localized: "Recovery \(value)."))
            }
        }
        if let effort = PerformanceContext.finite(effort) {
            let value = PerformanceFormat.effort(effort)
            let scale = UnitPrefs.resolveEffortScale(effortPreference)
            if scale == .whoop,
               let target = PerformanceContext.finite(NroopEffortTarget.value(day: day, raw: effortTargetsRaw, recovery: PerformanceContext.finite(recovery))) {
                let goal = PerformanceFormat.number(target, decimals: 1)
                if isToday {
                    result.append(String(localized: "Effort \(value) so far, for a target of \(goal)."))
                } else {
                    result.append(String(localized: "Effort \(value), for a target of \(goal)."))
                }
            } else if isToday {
                result.append(String(localized: "Effort \(value) so far."))
            } else {
                result.append(String(localized: "Effort \(value)."))
            }
        }
        return result
    }

    var body: some View {
        let facts = lines
        PerformancePanel {
            VStack(alignment: .leading, spacing: NoopMetrics.space2) {
                Label("Your Daily Outlook", systemImage: "sun.max").font(StrandFont.headline)
                if facts.isEmpty {
                    Text(verbatim: fallback)
                        .font(StrandFont.subhead).foregroundStyle(StrandPalette.textSecondary)
                } else {
                    ForEach(facts, id: \.self) { fact in
                        Text(verbatim: fact)
                            .font(StrandFont.subhead).foregroundStyle(StrandPalette.textSecondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
        }
    }
}
#endif
