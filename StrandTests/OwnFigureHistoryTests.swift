import XCTest
import Foundation
import WhoopStore
import WhoopProtocol
@testable import Strand
@testable import StrandAnalytics

/// A figure NROOP works out itself must read the same on its own day's page, in a trend and in an average.
final class OwnFigureHistoryTests: XCTestCase {
    static let noop = Repository.whoopSource + "-noop"
    static func night(_ end: Int, hours: Double, segments: Int = 20) -> CachedSleepSession {
        let start = end - Int(hours * 3600), step = (end - start) / segments, names = ["light", "deep", "light", "rem", "wake"]
        let json = "[" + (0..<segments).map { "{\"start\":\(start + $0 * step),\"end\":\(start + ($0 + 1) * step),\"stage\":\"\(names[$0 % 5])\"}" }.joined(separator: ",") + "]"
        return CachedSleepSession(startTs: start, endTs: end, efficiency: 0.92, restingHr: 52, avgHrv: 60, stagesJSON: json)
    }
    static func wake(_ day: String) -> Int { Int(PerformanceSnapshotModel.localNoon(day)!.timeIntervalSince1970) - 5 * 3600 }
    @MainActor static func randomSessions(nights: Int, until day: String, seed: UInt64) -> [CachedSleepSession] {
        var x = seed; func rnd(_ n: Int) -> Int { x = x &* 6364136223846793005 &+ 1442695040888963407; return Int((x >> 33) % UInt64(n)) }
        let noon = PerformanceSnapshotModel.localNoon(day)!; var out: [CachedSleepSession] = []
        for d in 0..<nights {
            if rnd(9) == 0 { continue }
            let w = Int(Calendar.current.date(byAdding: .day, value: -d, to: noon)!.timeIntervalSince1970) - 5 * 3600 + (rnd(240) - 120) * 60
            let s = night(w, hours: 4.5 + Double(rnd(50)) / 10, segments: 20 + rnd(40)); out.append(s)
            if rnd(5) == 0 { out.append(night(w + (5 + rnd(4)) * 3600, hours: 0.5 + Double(rnd(15)) / 10, segments: 6)) }
            if rnd(6) == 0 { out.append(night(s.startTs - 40 * 60, hours: 1.2, segments: 5)) }
            if rnd(8) == 0 { out.append(CachedSleepSession(startTs: w + 9 * 3600, endTs: w + 10 * 3600, efficiency: nil, restingHr: nil, avgHrv: nil, stagesJSON: nil, userEdited: true)) }
        }
        return out
    }
    @MainActor static func make(_ sessions: [CachedSleepSession]) async throws -> (Repository, WhoopStore) {
        let store = try await WhoopStore(path: NSTemporaryDirectory() + "own-\(UUID().uuidString).sqlite")
        _ = try await store.upsertSleepSessions(sessions, deviceId: noop)
        let repo = Repository(deviceId: Repository.whoopSource); repo.setStoreForTesting(store); await repo.refresh(); return (repo, store)
    }

    func testEveryTrendPointEqualsItsDaysOwnPage() async throws { try await points() }
    @MainActor private func points() async throws {
        let day = Repository.logicalDayKey(Date().addingTimeInterval(-86_400)); var compared = 0, averages = 0
        for seed in 1...5 {
            let (repo, _) = try await Self.make(Self.randomSessions(nights: 150, until: day, seed: UInt64(seed) * 7919))
            let ctx = PerformanceContext(day: day, domain: .today)!; var pages: [String: PerformanceSnapshot] = [:]
            for d in 0..<90 { let k = ctx.shiftedDay(by: -d); pages[k] = await PerformanceSnapshotModel.capture(repo: repo, context: PerformanceContext(day: k, domain: .sleep)!) }
            for key in OwnSleepFigures.metrics {
                let trend = await PerformanceSnapshotModel.capture(repo: repo, context: PerformanceContext(day: day, domain: .trend, metric: key, windowDays: 90)!, scope: .trend)
                let byDay = Dictionary(uniqueKeysWithValues: trend.series[key]!.map { ($0.day, $0.value) })
                for (k, page) in pages {
                    if (page.value("sleep_total_min") ?? 0) > 0, page.value("sleep_debt_min") != nil { XCTAssertEqual(byDay[k], page.value(key), "\(key) \(k) seed \(seed)"); compared += 1 }
                    else { XCTAssertNil(byDay[k], "\(key) \(k): a day without a night must stay a gap") }
                }
                let own = await PerformanceSnapshotModel.ownAverages([key], before: day, repo: repo)[key]
                let hand = (1...30).compactMap { d -> Double? in let p = pages[ctx.shiftedDay(by: -d)]!; return p.value("sleep_debt_min") != nil ? p.value(key) : nil }
                XCTAssertEqual(own ?? -1, hand.reduce(0, +) / Double(hand.count), accuracy: 1e-9); averages += 1
            }
        }
        XCTAssertGreaterThan(compared, 1_000); XCTAssertEqual(averages, 20)
    }

    /// Worked out by the code that predates the shared function (97d92d0e), on a fixed set of nights with naps and gaps.
    /// Comparing the page with the trend cannot see a mistake in what they now share; these can.
    func testFiguresAreTheOnesThePageAlwaysShowed() async throws { try await golden() }
    @MainActor private func golden() async throws {
        let last = PerformanceContext(day: "2026-12-18", domain: .sleep)!, noon = PerformanceSnapshotModel.localNoon(last.day)!
        func night(_ end: Int, _ minutes: Int) -> CachedSleepSession { Self.night(end, hours: Double(minutes) / 60, segments: 10) }
        var sessions: [CachedSleepSession] = []
        for d in 0..<40 where d % 11 != 7 {
            let wake = Int(Calendar.current.date(byAdding: .day, value: -d, to: noon)!.timeIntervalSince1970) - 5 * 3_600 + ((d * 37) % 120 - 60) * 60
            sessions.append(night(wake, 330 + (d * 53) % 200))
            if d % 6 == 2 { sessions.append(night(wake + 7 * 3_600, 40 + d)) }
        }
        let (repo, _) = try await Self.make(sessions)
        let expected: [(back: Int, values: [Double])] = [
            (0, [655.100000, 215.100000, 40.299191, 52.859548]), (2, [645.700000, 144.800000, 59.222549, 45.279519]),
            (5, [643.300000, 180.000000, 49.121716, 38.615741]), (8, [640.300000, 175.300000, 50.226456, 38.564046]),
            (13, [590.800000, 140.500000, 56.736628, 42.728320]), (20, [633.800000, 150.600000, 56.800252, 44.579529])]
        for (back, values) in expected {
            let day = last.shiftedDay(by: -back)
            let page = await PerformanceSnapshotModel.capture(repo: repo, context: PerformanceContext(day: day, domain: .sleep)!)
            for (key, value) in zip(["sleep_need_min", "sleep_debt_min", "hours_vs_needed_pct", "sleep_consistency"], values) {
                XCTAssertEqual(page.value(key) ?? -1, value, accuracy: 1e-5, "\(key) on \(day)")
            }
        }
    }

    /// Long nights 32 days back and more: they count through the 45-day look-back, and no further (values from 97d92d0e).
    func testNeedLooksBackFortyFiveDays() async throws { try await lookBack() }
    @MainActor private func lookBack() async throws {
        let last = PerformanceContext(day: "2026-12-18", domain: .sleep)!, noon = PerformanceSnapshotModel.localNoon(last.day)!
        var sessions: [CachedSleepSession] = []
        for d in 0..<60 {
            let date = Calendar.current.date(byAdding: .day, value: -d, to: noon)!
            let minutes: Int = d >= 32 ? 640 : 560 + (d * 53) % 40
            sessions.append(Self.night(Int(date.timeIntervalSince1970) - 5 * 3_600, hours: Double(minutes) / 60, segments: 10))
        }
        let (repo, _) = try await Self.make(sessions)
        let expected: [(back: Int, need: Double, debt: Double)] = [(0, 569.8, 67.0), (6, 571.7, 51.3)]
        for (back, need, debt) in expected {
            let page = await PerformanceSnapshotModel.capture(repo: repo, context: PerformanceContext(day: last.shiftedDay(by: -back), domain: .sleep)!)
            XCTAssertEqual(page.value("sleep_need_min") ?? -1, need, accuracy: 1e-5)
            XCTAssertEqual(page.value("sleep_debt_min") ?? -1, debt, accuracy: 1e-5)
        }
    }

    /// The Sleep page draws its week beside its averages: each bar is the figure of that day's own page, and stops there.
    func testTheWeekIsMadeOfEachDaysOwnFigure() async throws { try await week() }
    @MainActor private func week() async throws {
        let day = "2026-12-18", ctx = PerformanceContext(day: day, domain: .sleep)!
        let (repo, _) = try await Self.make(Self.randomSessions(nights: 45, until: day, seed: 20_261_218))
        let found = await PerformanceSnapshotModel.ownHistory(OwnSleepFigures.metrics, day: day, repo: repo)
        let averages = await PerformanceSnapshotModel.ownAverages(OwnSleepFigures.metrics, before: day, repo: repo)
        XCTAssertEqual(found.averages, averages)
        XCTAssertEqual(found.averages.count, 4)
        var measured = 0
        for back in 0..<7 {
            let date = ctx.shiftedDay(by: -back)
            let page = await PerformanceSnapshotModel.capture(repo: repo, context: PerformanceContext(day: date, domain: .sleep)!)
            for key in OwnSleepFigures.metrics {
                let bar = found.week[key]?.first { $0.day == date }?.value
                XCTAssertEqual(bar, page.value("sleep_debt_min") == nil ? nil : page.value(key), "\(key) \(date)")
                if bar != nil { measured += 1 }
            }
        }
        XCTAssertGreaterThan(measured, 16)
        XCTAssertTrue(found.week.values.allSatisfy { $0.allSatisfy { ctx.contains($0.day) } }, "seven days, no more")
    }

    func testAnImportedValueIsNeverReplaced() async throws { try await imported() }
    @MainActor private func imported() async throws {
        let day = "2026-12-30", ctx = PerformanceContext(day: day, domain: .today)!
        let (repo, store) = try await Self.make((0..<12).map { Self.night(Self.wake(ctx.shiftedDay(by: -$0)), hours: 7.5) })
        _ = try await store.upsertMetricSeries([.init(day: ctx.shiftedDay(by: -3), key: "sleep_need_min", value: 501)], deviceId: Repository.whoopSource)
        let s = await PerformanceSnapshotModel.ownSeries(["sleep_need_min"], from: ctx.shiftedDay(by: -6), to: day, repo: repo)["sleep_need_min"]!
        XCTAssertEqual(s.first { $0.day == ctx.shiftedDay(by: -3) }?.value, 501); XCTAssertEqual(s.count, 7)
    }

    func testStrengthCountsRecordedSessionsAndWornDaysOnly() async throws { try await strength() }
    @MainActor private func strength() async throws {
        let day = "2026-12-30", ctx = PerformanceContext(day: day, domain: .today)!; let (repo, store) = try await Self.make([])
        let noon = Int(PerformanceSnapshotModel.localNoon(day)!.timeIntervalSince1970)
        func w(_ t: Int, _ min: Int, _ sport: String) -> WorkoutRow { WorkoutRow(startTs: t, endTs: t + min * 60, sport: sport, source: "manual", durationS: Double(min * 60), energyKcal: nil, avgHr: 120, maxHr: 150, strain: 20, distanceM: nil, zonesJSON: nil, notes: nil, steps: nil) }
        _ = try await store.upsertWorkouts([w(noon, 50, "Weightlifting"), w(noon + 7200, 30, "Running"), w(noon - 2 * 86_400, 20, "Strength")], deviceId: Repository.whoopSource)
        func row(_ d: String) -> DailyMetric { DailyMetric(day: d, totalSleepMin: nil, efficiency: nil, deepMin: nil, remMin: nil, lightMin: nil, disturbances: nil, restingHr: nil, avgHrv: nil, recovery: nil, strain: 30, exerciseCount: nil) }
        _ = try await store.upsertDailyMetrics([row(day), row(ctx.shiftedDay(by: -1)), row(ctx.shiftedDay(by: -2))], deviceId: Self.noop); await repo.refresh()
        let page = await PerformanceSnapshotModel.capture(repo: repo, context: PerformanceContext(day: day, domain: .effort)!)
        XCTAssertEqual(page.value("strength_min"), 50)
        let rest = await PerformanceSnapshotModel.capture(repo: repo, context: PerformanceContext(day: ctx.shiftedDay(by: -1), domain: .effort)!)
        XCTAssertEqual(rest.value("strength_min"), 0, "a worn day without a strength session")
        let unworn = await PerformanceSnapshotModel.capture(repo: repo, context: PerformanceContext(day: ctx.shiftedDay(by: -4), domain: .effort)!)
        XCTAssertNil(unworn.value("strength_min"))
        let s = await PerformanceSnapshotModel.ownSeries(["strength_min"], from: ctx.shiftedDay(by: -4), to: day, repo: repo)["strength_min"]!
        XCTAssertEqual(s.map(\.value), [20, 0, 50]); XCTAssertEqual(s.first?.day, ctx.shiftedDay(by: -2), "days without a score stay gaps")
    }

    func testZoneHistory() async throws { try await zones() }
    @MainActor private func zones() async throws {
        ZoneHistory.resetForTest(); let suite = UserDefaults(suiteName: "zones-\(UUID().uuidString)")!
        let today = "2026-12-30", ctx = PerformanceContext(day: today, domain: .effort)!, (repo, store) = try await Self.make([])
        func insert(_ d: Int, _ bpm: Int, _ n: Int, _ from: Int = 0) async throws { let t = Int(PerformanceSnapshotModel.localNoon(ctx.shiftedDay(by: -d))!.timeIntervalSince1970); var s = Streams(); s.hr = (from..<(from + n)).map { HRSample(ts: t + $0, bpm: bpm) }; _ = try await store.insert(s, deviceId: Repository.whoopSource) }
        for d in [1, 2, 5] { try await insert(d, d == 2 ? 175 : 120, 1800) }
        repo.strainProfile = .init(hrMax: 193, sex: "male")
        var n = await ZoneHistory.fill(repo: repo, today: today, defaults: suite); XCTAssertEqual(n, 3, "only days with heart rate are written")
        n = await ZoneHistory.fill(repo: repo, today: today, defaults: suite); XCTAssertEqual(n, 0)
        for d in [1, 2, 5] { let k = ctx.shiftedDay(by: -d), v = try await store.metricSeries(deviceId: Self.noop, key: d == 2 ? "hr_zones45_min" : "hr_zones13_min", from: k, to: k).first?.value; XCTAssertEqual(v, 30) }
        try await insert(1, 120, 600, 1800); n = await ZoneHistory.fill(repo: repo, today: today, defaults: suite); XCTAssertEqual(n, 1, "late rows on a recent day")
        try await insert(5, 120, 600, 1800); n = await ZoneHistory.fill(repo: repo, today: today, defaults: suite); XCTAssertEqual(n, 0, "older days wait for the hourly check")
        n = await ZoneHistory.fill(repo: repo, today: today, now: Date().addingTimeInterval(3_700), defaults: suite); XCTAssertEqual(n, 1)
        repo.strainProfile = .init(hrMax: 185, sex: "male"); ZoneHistory.resetForTest(); n = await ZoneHistory.fill(repo: repo, today: today, defaults: suite); XCTAssertEqual(n, 3, "another maximum heart rate moves every zone")
        _ = try await store.upsertMetricSeries([.init(day: ctx.shiftedDay(by: -1), key: "hr_zones13_min", value: 12)], deviceId: Repository.whoopSource)
        let s = await PerformanceSnapshotModel.capture(repo: repo, context: PerformanceContext(day: today, domain: .effort)!)
        XCTAssertEqual(s.series["hr_zones13_min"]?.first { $0.day == ctx.shiftedDay(by: -1) }?.value, 12, "WHOOP's own figure wins")
    }
}
