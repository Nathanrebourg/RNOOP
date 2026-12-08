import Foundation
import StrandAnalytics
import WhoopStore
import WhoopProtocol

/// Daily Effort target on WHOOP's 0–21 scale, adjustable by the user and kept per day.
/// The default is NROOP's suggestion from today's recovery (middle of the CoupledView band).
enum NroopEffortTarget {
    static let storageKey = "nroop.effortTargets"
    static let maxKept = 60
    static let range: ClosedRange<Double> = 0...21

    /// Stored form: "2026-11-28=16.5;2026-11-27=14".
    static func parse(_ raw: String) -> [String: Double] {
        var out: [String: Double] = [:]
        for part in raw.split(separator: ";") {
            let pair = part.split(separator: "=")
            if pair.count == 2, let value = Double(pair[1]), value.isFinite { out[String(pair[0])] = value }
        }
        return out
    }

    static func encode(_ values: [String: Double]) -> String {
        values.keys.sorted(by: >).prefix(maxKept)
            .map { "\($0)=\(String(format: "%.1f", values[$0] ?? 0))" }.joined(separator: ";")
    }

    static func setting(_ value: Double, day: String, in raw: String) -> String {
        var values = parse(raw)
        values[day] = min(range.upperBound, max(range.lowerBound, (value * 2).rounded() / 2))
        return encode(values)
    }

    static func suggested(recovery: Double?) -> Double? {
        guard let band = CoupledView.optimalStrainRange(recovery: recovery) else { return nil }
        return Double(band.lowerBound + band.upperBound) / 2
    }

    /// The user's choice for the day, else the suggestion (nil when neither exists).
    static func value(day: String, raw: String, recovery: Double?) -> Double? {
        parse(raw)[day] ?? suggested(recovery: recovery)
    }

    enum Status { case below, inZone, above }

    /// Within one Effort point of the target counts as "in the zone".
    static func status(current: Double, target: Double) -> Status {
        let diff = current - target
        return diff < -1 ? .below : diff <= 1 ? .inZone : .above
    }
}

/// Today's running Effort (0–21) from real strap HR since the day began, refreshed while a screen shows it.
/// Same window and parameters as the home ring and the classic Today screen.
@MainActor
final class DayEffortTracker: ObservableObject {
    @Published private(set) var current: Double?
    /// Effort points per minute over the last 10 minutes of real HR (nil without enough samples).
    @Published private(set) var ratePerMinute: Double?

    func run(repo: Repository, profile: ProfileStore, interval: TimeInterval = 20) async {
        while !Task.isCancelled {
            await refresh(repo: repo, profile: profile)
            try? await Task.sleep(nanoseconds: UInt64(interval * 1_000_000_000))
        }
    }

    func refresh(repo: Repository, profile: ProfileStore) async {
        let today = Repository.logicalDayKey(Date())
        let calendar = Calendar.current
        var from = Int(calendar.startOfDay(for: Date()).timeIntervalSince1970)
        let dayCycle = DayCycleMode.persisted(UserDefaults.standard.string(forKey: DayCycleMode.storageKey))
        if dayCycle == .sleepOnset {
            let markers = await repo.exploreSeries(key: DayCycleIntelligenceIntegration.onsetKey, source: Repository.whoopSource)
            if let onset = markers.last(where: { $0.day == today }), onset.value.isFinite, onset.value > 0 { from = Int(onset.value) }
        }
        let now = Int(Date().timeIntervalSince1970)
        let samples = await repo.hrSamples(from: from, to: max(from, now), limit: 200_000)
        let stored = repo.days.first(where: { $0.day == today })?.strain
        let maxHR = profile.effortHRmax
        let restHR = repo.days.first(where: { $0.day == today })?.restingHr.map(Double.init) ?? StrainScorer.defaultRestingHR
        let method = PuffinExperiment.effortMethod
        let sex = profile.sex
        let result: (Double?, Double?) = await Task.detached(priority: .utility) {
            let nowValue = StrainScorer.strain(samples, maxHR: maxHR, restingHR: restHR, method: method, sex: sex)
            let cut = now - 600
            let recent = samples.filter { $0.ts > cut }
            var rate: Double?
            if recent.count >= 60, let nowValue,
               let before = StrainScorer.strain(samples.filter { $0.ts <= cut }, maxHR: maxHR, restingHR: restHR, method: method, sex: sex) {
                rate = max(0, (nowValue - before) * (21.0 / 100.0) / 10.0)
            }
            return (nowValue, rate)
        }.value
        guard !Task.isCancelled else { return }
        let effective = StrainScorer.effectiveEffort(live: result.0, stored: stored)
        let newCurrent = effective.map { $0 * (21.0 / 100.0) }
        if current != newCurrent { current = newCurrent }
        if ratePerMinute != result.1 { ratePerMinute = result.1 }
    }
}
