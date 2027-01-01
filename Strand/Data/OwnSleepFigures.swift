import Foundation
import StrandAnalytics
import WhoopStore

/// The sleep figures NROOP works out itself for one day, from the nights up to it: need, debt and consistency.
/// A WHOOP import stores them; a strap-only install does not. The day's own page and every series go through here, so
/// a trend cannot state another number than the page it was opened from.
struct OwnSleepFigures: Equatable {
    static let metrics = ["hours_vs_needed_pct", "sleep_consistency", "sleep_need_min", "sleep_debt_min"]

    /// Base need plus the debt the nights before left.
    let needMinutes: Double
    let baseNeedMinutes: Double
    /// Debt after the last recorded night up to this day.
    let debtMinutes: Double
    /// Nil unless the day's own main night was recorded.
    let consistency: Double?
    /// Nights before this one that say how long the user sleeps.
    let recordedNights: Int
    /// The day has a night with sleep in it: only then does its debt belong to it.
    let hasNight: Bool

    /// The recorded nights, grouped once. Stages are decoded only for those a day from `firstDay` on looks back to.
    @MainActor final class History {
        fileprivate struct Night { let session: CachedSleepSession; let wakeDay: String; let credited: Double }
        fileprivate struct Day { let key: String; let nights: [Night]; let asleep: Double }
        fileprivate let days: [Day]
        private let spans: [(wakeDay: String, start: Int, end: Int)]
        /// The bedtime learner's day keys, made once per UTC offset (two a year), not once per day asked about.
        private var blocks: [Int: [SleepStageTotals.HistoryBlock]] = [:]

        init(_ sessions: [CachedSleepSession], firstDay: String) {
            func wakeDay(_ session: CachedSleepSession) -> String {
                Repository.localDayKey(Date(timeIntervalSince1970: TimeInterval(session.endTs)))
            }
            let oldest = PerformanceContext(day: firstDay, domain: .sleep)?.shiftedDay(by: -46) ?? ""
            days = SleepModel.navDays(navSessions: sessions.filter { wakeDay($0) >= oldest }).reversed().compactMap { group in
                let nights = group.map { Night(session: $0, wakeDay: wakeDay($0), credited: SleepView.creditedMinutes($0)) }
                guard let first = nights.first else { return nil }
                return Day(key: first.wakeDay, nights: nights, asleep: nights.reduce(0) { $0 + $1.credited })
            }
            spans = sessions.filter { $0.endTs > $0.effectiveStartTs }
                .map { (wakeDay($0), $0.effectiveStartTs, $0.endTs) }.sorted { $0.0 < $1.0 }
        }

        func hasNight(on day: String) -> Bool { days.contains { $0.key == day && $0.asleep > 0 } }

        /// What a page shows as the day's total when several blocks, or an edited one, make it up.
        func replacesStoredTotal(on day: String) -> Double? {
            guard let found = days.first(where: { $0.key == day }), found.asleep > 0,
                  found.nights.count > 1 || found.nights.contains(where: { $0.session.userEdited }) else { return nil }
            return found.asleep
        }
        func asleepMinutes(on day: String) -> Double? { days.first { $0.key == day && $0.asleep > 0 }?.asleep }

        fileprivate func before(_ day: String, offset: Int) -> [SleepStageTotals.HistoryBlock] {
            let all = blocks[offset] ?? spans.map {
                SleepStageTotals.HistoryBlock(start: $0.start, end: $0.end,
                                              dayKey: AnalyticsEngine.dayString($0.start + ($0.end - $0.start) / 2, offsetSec: offset))
            }
            blocks[offset] = all
            return Array(all[..<(spans.firstIndex { $0.wakeDay >= day } ?? spans.count)])
        }
    }

    @MainActor static func build(day: String, history: History) -> OwnSleepFigures? {
        guard let noon = PerformanceSnapshotModel.localNoon(day),
              let lower = Calendar.current.date(byAdding: .day, value: -45, to: noon) else { return nil }
        let offset = TimeZone.current.secondsFromGMT(for: noon)
        let habitual = SleepStageTotals.habitualMidsleepSec(history.before(day, offset: offset), offsetSec: offset)
        let lowerTs = Int(lower.timeIntervalSince1970), lowerDay = Repository.localDayKey(lower)
        var mains: [History.Night] = []
        var totals: [(day: String, totalSleepMin: Double?)] = []
        for entry in history.days where entry.key <= day && entry.key >= lowerDay {
            let nights = entry.nights.filter { $0.session.endTs >= lowerTs }
            guard !nights.isEmpty else { continue }
            if let main = SleepView.mainNightGroup(nights.map(\.session), habitualMidsleepSec: habitual).first,
               let night = nights.first(where: { $0.session.startTs == main.startTs }) { mains.append(night) }
            let asleep = nights.reduce(0) { $0 + $1.credited }
            totals.append((entry.key, asleep > 0 ? asleep : nil))
        }
        let hours = mains.filter { $0.wakeDay < day && $0.credited > 0 }.map { $0.credited / 60 }
        let base = AnalyticsEngine.Rest.personalizedNeedHours(nightlyHours: hours, age: nil)
        return OwnSleepFigures(
            needMinutes: base * 60 + SleepDebt.ledger(series: totals.filter { $0.day < day }, needHours: base).magnitudeMin,
            baseNeedMinutes: base * 60,
            debtMinutes: SleepDebt.ledger(series: totals, needHours: base).magnitudeMin,
            consistency: mains.last?.wakeDay == day
                ? SleepModel.consistencySeries(days: [], sleeps: mains.suffix(14).map(\.session), importedSleep: [:]).latest : nil,
            recordedNights: hours.count,
            hasNight: totals.last?.day == day && totals.last?.totalSleepMin != nil)
    }
}
