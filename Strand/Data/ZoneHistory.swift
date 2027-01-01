import Foundation
import StrandAnalytics
import WhoopProtocol
import WhoopStore

/// Zone minutes of finished days. Only a WHOOP import stores them, so a strap-only install had today's figure and no
/// past: one bar in the week, no average, an empty trend. Worked out once per day from the strap's heart rate, by the
/// same rule as the day's own page, and kept under the keys every screen already reads.
@MainActor enum ZoneHistory {
    static let days = 30
    static let witnessKey = "nroop.zoneHistory.v1"
    private static var running = false
    private static var fullCheckAt: Date?

    /// Zones 1–3 and 4–5, or nil without usable heart rate.
    nonisolated static func minutes(_ samples: [HRSample], hrMax: Double) -> (low: Double, high: Double)? {
        let valid = samples.filter { (30...220).contains($0.bpm) }
        guard valid.count > 1, hrMax.isFinite, hrMax > 0 else { return nil }
        let time = HRZones.timeInZone(valid, zoneSet: HRZones.zones(maxHR: hrMax))
        return ((1...3).reduce(0.0) { $0 + time.seconds(inZone: $1) } / 60,
                (4...5).reduce(0.0) { $0 + time.seconds(inZone: $1) } / 60)
    }

    /// Days whose heart rate or maximum heart rate moved since they were worked out, or that were never done. The last
    /// three are checked every time; all thirty at most once an hour, since each check counts a day of samples.
    @discardableResult
    static func fill(repo: Repository, today: String, now: Date = Date(), defaults: UserDefaults = .standard) async -> Int {
        guard !running, let hrMax = repo.strainProfile?.hrMax, hrMax.isFinite, hrMax > 0,
              let context = PerformanceContext(day: today, domain: .effort), let store = await repo.storeHandle() else { return 0 }
        running = true
        defer { running = false }
        let full = fullCheckAt.map { now.timeIntervalSince($0) < 0 || now.timeIntervalSince($0) >= 3_600 } ?? true
        let target = Repository.whoopSource + "-noop"
        var witnesses = (defaults.dictionary(forKey: witnessKey) as? [String: String]) ?? [:]
        let stored = Set(((try? await store.metricSeries(deviceId: target, key: "hr_zones13_min", from: context.shiftedDay(by: -days),
                                                         to: today)) ?? []).map(\.day))
        var written = 0
        for offset in 1...(full ? days : 3) {
            guard !Task.isCancelled else { return written }
            let day = context.shiftedDay(by: -offset)
            guard let noon = PerformanceSnapshotModel.localNoon(day),
                  let range = Calendar.current.dateInterval(of: .day, for: noon) else { continue }
            let from = Int(range.start.timeIntervalSince1970), to = Int(range.end.timeIntervalSince1970) - 1
            let witness = await repo.hrFingerprintUnion(from: from, to: to) + "|\(Int(hrMax.rounded()))"
            if witnesses[day] == witness, stored.contains(day) { continue }
            let samples = await repo.hrSamples(from: from, to: to, limit: to - from + 1)
            guard let found = await runUnescalated({ minutes(samples, hrMax: hrMax) }) else { continue }
            let points = [MetricPoint(day: day, key: "hr_zones13_min", value: found.low),
                          MetricPoint(day: day, key: "hr_zones45_min", value: found.high)]
            guard (try? await store.upsertMetricSeries(points, deviceId: target)) != nil else { continue }
            witnesses[day] = witness
            written += 1
            defaults.set(witnesses.filter { $0.key >= context.shiftedDay(by: -days) }, forKey: witnessKey)
        }
        if full { fullCheckAt = now }
        return written
    }

    static func resetForTest() { fullCheckAt = nil; running = false }
}
