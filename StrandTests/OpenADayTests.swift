import XCTest
import WhoopProtocol
import WhoopStore
@testable import Strand

/// Opening a day must not read its raw night again when the stored row already holds everything that read can give.
@MainActor
final class OpenADayTests: XCTestCase {
    private let day = "2026-12-20"
    private var noon: Int { Int(PerformanceSnapshotModel.localNoon(day)!.timeIntervalSince1970) }

    private func row(rhr: Int? = 52, hrv: Double? = 58, resp: Double? = 15.2, skin: Double? = 34.1) -> DailyMetric {
        DailyMetric(day: day, totalSleepMin: 400, efficiency: 0.9, deepMin: 60, remMin: 90, lightMin: 250, disturbances: nil,
                    restingHr: rhr, avgHrv: hrv, recovery: 60, strain: 30, exerciseCount: 0, skinTempDevC: 0.2,
                    respRateBpm: resp, skinTempC: skin)
    }

    private func repository(_ stored: DailyMetric) async throws -> Repository {
        let store = try await WhoopStore.inMemory()
        let night = CachedSleepSession(startTs: noon - 12 * 3_600, endTs: noon - 5 * 3_600, efficiency: 0.9, restingHr: 51, avgHrv: 61,
                                       stagesJSON: "[{\"start\":\(noon - 12 * 3_600),\"end\":\(noon - 5 * 3_600),\"stage\":\"light\"}]")
        _ = try await store.upsertSleepSessions([night], deviceId: Repository.whoopSource + "-noop")
        _ = try await store.upsertDailyMetrics([stored], deviceId: Repository.whoopSource + "-noop")
        let workouts = [0, 10, -10].map { offset in
            WorkoutRow(startTs: noon + offset * 86_400, endTs: noon + offset * 86_400 + 1_800, sport: "Running", source: "manual",
                       durationS: 1_800, energyKcal: nil, avgHr: 120, maxHr: 150, strain: 20, distanceM: nil, zonesJSON: nil,
                       notes: nil, steps: nil)
        }
        _ = try await store.upsertWorkouts(workouts, deviceId: Repository.whoopSource)
        let repo = Repository(deviceId: Repository.whoopSource)
        repo.setStoreForTesting(store)
        await repo.refresh()
        return repo
    }

    func testACompleteRowLeavesTheRawNightAlone() async throws {
        let repo = try await repository(row())
        let snapshot = await PerformanceSnapshotModel.capture(repo: repo, context: PerformanceContext(day: day, domain: .today)!)
        XCTAssertNil(repo.loadFireCounts["nightVitals"])
        XCTAssertEqual(snapshot.value("hrv"), 58)
    }

    func testAnyMissingValueStillReadsTheNight() async throws {
        for stored in [row(rhr: nil), row(hrv: nil), row(resp: nil), row(skin: nil)] {
            let repo = try await repository(stored)
            let snapshot = await PerformanceSnapshotModel.capture(repo: repo, context: PerformanceContext(day: day, domain: .today)!)
            XCTAssertEqual(repo.loadFireCounts["nightVitals"], 1)
            XCTAssertEqual(snapshot.value("hrv"), stored.avgHrv ?? 61)
            XCTAssertEqual(snapshot.value("rhr"), Double(stored.restingHr ?? 51))
        }
    }

    func testOnlyTheWorkoutsAroundTheDayAreRead() async throws {
        let repo = try await repository(row())
        let around = await repo.workoutRows(around: day)
        XCTAssertEqual(around.map(\.startTs), [noon])
        let all = await repo.workoutRows(days: 4_000)
        XCTAssertEqual(all.count, 3)
    }

    func testAnotherScreensCaptureIsThereAtOnceAndNeverOutlivesARefresh() async throws {
        let repo = try await repository(row())
        let home = PerformanceContext(day: day, domain: .today)!, sleep = PerformanceContext(day: day, domain: .sleep)!
        XCTAssertNil(repo.performanceSnapshotCache.cached(repo: repo, context: sleep))
        _ = await repo.performanceSnapshotCache.value(repo: repo, context: home)
        XCTAssertEqual(repo.performanceSnapshotCache.cached(repo: repo, context: sleep)?.context, sleep)
        repo.performanceSnapshotCache.invalidate()
        XCTAssertNil(repo.performanceSnapshotCache.cached(repo: repo, context: sleep))
    }
}
