import SwiftUI
import StrandDesign
import StrandAnalytics

/// Day Effort versus the user's target (0–21 scale): current, remaining, live status and, only when
/// the last ten minutes of real heart rate allow it, a pace-based time estimate.
struct EffortTargetProgressView: View {
    @EnvironmentObject private var model: AppModel
    @AppStorage(NroopEffortTarget.storageKey) private var targetsRaw = ""
    @AppStorage(UnitPrefs.effortScaleKey) private var effortPreference = EffortScale.whoop.rawValue
    @StateObject private var tracker = DayEffortTracker()
    var showsPicker = false

    private var today: String { Repository.logicalDayKey(Date()) }
    private var recovery: Double? { model.repo.days.first(where: { $0.day == today })?.recovery }
    private var target: Double? { NroopEffortTarget.value(day: today, raw: targetsRaw, recovery: recovery) }

    var body: some View {
        Group {
            if UnitPrefs.resolveEffortScale(effortPreference) == .whoop {
                if let target {
                    content(target)
                } else if showsPicker {
                    Button {
                        targetsRaw = NroopEffortTarget.setting(10.0, day: today, in: targetsRaw)
                    } label: {
                        Label("Set a target", systemImage: "scope")
                            .font(StrandFont.subhead)
                    }
                    .buttonStyle(.bordered)
                }
            }
        }
        .task { await tracker.run(repo: model.repo, profile: model.profile) }
    }

    private func content(_ target: Double) -> some View {
        let current = tracker.current
        let color = statusColor(current: current, target: target)
        return VStack(alignment: .leading, spacing: NoopMetrics.space2) {
            HStack {
                Label("Daily Effort target", systemImage: "scope").font(StrandFont.headline)
                Spacer()
                if let current {
                    Text(statusTitle(current: current, target: target)).font(StrandFont.subhead).foregroundStyle(color)
                }
            }
            if showsPicker {
                Stepper(value: Binding(get: { target },
                                       set: { targetsRaw = NroopEffortTarget.setting($0, day: today, in: targetsRaw) }),
                        in: NroopEffortTarget.range, step: 0.5) {
                    Text("Target \(String(format: "%.1f", target)) / 21").font(StrandFont.subhead).monospacedDigit()
                }
            }
            ZStack(alignment: .leading) {
                GeometryReader { geo in
                    Capsule().fill(StrandPalette.textPrimary.opacity(0.1))
                    if let current {
                        Capsule().fill(color).frame(width: geo.size.width * min(1, max(0, current / 21)))
                    }
                    Rectangle().fill(StrandPalette.textPrimary)
                        .frame(width: 2, height: 14)
                        .offset(x: geo.size.width * min(1, max(0, target / 21)) - 1, y: -3)
                }
            }
            .frame(height: 8)
            HStack {
                stat(String(localized: "Current"), current.map { String(format: "%.1f", $0) } ?? "—")
                stat(String(localized: "Target"), String(format: "%.1f", target))
                stat(String(localized: "Remaining"), current.map { String(format: "%.1f", max(0, target - $0)) } ?? "—")
            }
            if let current, let minutes = minutesToTarget(current: current, target: target) {
                Text("About \(minutes) min to reach your target at the pace of the last 10 minutes (estimate).")
                    .font(StrandFont.footnote).foregroundStyle(StrandPalette.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if current == nil {
                Text("Effort appears once enough heart rate has been recorded today.")
                    .font(StrandFont.footnote).foregroundStyle(StrandPalette.textSecondary)
            }
        }
        .padding(NoopMetrics.space4)
        .background(PerformanceDesign.panelTop, in: RoundedRectangle(cornerRadius: PerformanceDesign.panelRadius))
    }

    private func stat(_ title: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title).font(StrandFont.footnote).foregroundStyle(StrandPalette.textSecondary)
            Text(value).font(StrandFont.title2).monospacedDigit()
        }.frame(maxWidth: .infinity, alignment: .leading)
    }

    private func minutesToTarget(current: Double, target: Double) -> Int? {
        guard let rate = tracker.ratePerMinute, rate >= 0.02, target - current > 1 else { return nil }
        let minutes = (target - current) / rate
        return minutes.isFinite && minutes <= 240 ? Int(minutes.rounded(.up)) : nil
    }

    private func statusTitle(current: Double, target: Double) -> String {
        switch NroopEffortTarget.status(current: current, target: target) {
        case .below: return String(localized: "Below target")
        case .inZone: return String(localized: "In the zone")
        case .above: return String(localized: "Above target")
        }
    }

    private func statusColor(current: Double?, target: Double) -> Color {
        guard let current else { return PerformanceDesign.effort }
        switch NroopEffortTarget.status(current: current, target: target) {
        case .below: return PerformanceDesign.effort
        case .inZone: return PerformanceDesign.recoveryHigh
        case .above: return PerformanceDesign.recoveryMedium
        }
    }
}
