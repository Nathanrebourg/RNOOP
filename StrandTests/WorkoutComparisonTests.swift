import XCTest
import WhoopProtocol
import WhoopStore
import StrandAnalytics
@testable import Strand

/// A session's page: what it is compared with, and how its heart-rate time splits into zones.
final class WorkoutComparisonTests: XCTestCase {
    private static let start = 1_766_500_000
    private static let day = 86_400

    private func session(daysBefore: Double = 0, sport: String = "Running", strain: Double? = 40, kcal: Double? = 300,
                         avgHr: Int? = 130, maxHr: Int? = 165, seconds: Int = 1_800, distance: Double? = nil,
                         steps: Int? = nil, source: String = "manual") -> WorkoutRow {
        let from = Self.start - Int(daysBefore * Double(Self.day))
        return WorkoutRow(startTs: from, endTs: from + seconds, sport: sport, source: source, durationS: Double(seconds),
                          energyKcal: kcal, avgHr: avgHr, maxHr: maxHr, strain: strain, distanceM: distance,
                          zonesJSON: nil, notes: nil, steps: steps)
    }

    // MARK: - averages

    func testTwoEarlierSessionsGiveNoAverage() {
        XCTAssertNil(WorkoutComparison.build(for: session(), among: [session(daysBefore: 1), session(daysBefore: 2)]))
    }

    func testThreeEarlierSessionsGiveTheExactMean() throws {
        let earlier = [session(daysBefore: 1, strain: 30, kcal: 200, avgHr: 120, maxHr: 150, seconds: 1_200, distance: 4_000, steps: 900),
                       session(daysBefore: 8, strain: 45, kcal: 330, avgHr: 131, maxHr: 166, seconds: 1_800, distance: 5_000, steps: 1_000),
                       session(daysBefore: 29, strain: 60, kcal: 400, avgHr: 140, maxHr: 170, seconds: 3_000, distance: 9_000, steps: 2_300)]
        let found = try XCTUnwrap(WorkoutComparison.build(for: session(), among: earlier))
        XCTAssertEqual(found.sessions, 3)
        XCTAssertEqual(found.strain, 45)
        XCTAssertEqual(found.energyKcal, 310)
        XCTAssertEqual(try XCTUnwrap(found.avgHr), 391.0 / 3, accuracy: 1e-9)
        XCTAssertEqual(found.maxHr, 162)
        XCTAssertEqual(found.durationS, 2_000)
        XCTAssertEqual(found.distanceM, 6_000)
        XCTAssertEqual(found.steps, 1_400)
    }

    /// The three that count, whatever else is in the list.
    func testOnlyEarlierSessionsOfThisSportCount() throws {
        let three = [session(daysBefore: 1, strain: 30), session(daysBefore: 2, strain: 40), session(daysBefore: 30, strain: 50)]
        let others = [session(strain: 99),                                            // the workout itself
                      session(strain: 99, seconds: 0),                                // a copy of it without a duration
                      session(daysBefore: 0.01, strain: 99, source: "apple-health"),  // the same one, from another source
                      session(daysBefore: -1, strain: 99),                            // a later one
                      session(daysBefore: 3, sport: "Cycling", strain: 99),
                      session(daysBefore: 30.5, strain: 99)]                          // before the 30 days
        let found = try XCTUnwrap(WorkoutComparison.build(for: session(), among: others + three))
        XCTAssertEqual(found.sessions, 3)
        XCTAssertEqual(found.strain, 40)
        XCTAssertNil(WorkoutComparison.build(for: session(), among: others + Array(three.prefix(2))))
    }

    /// Each figure stands on three sessions that recorded it; the others keep theirs.
    func testAFigureRecordedTwiceHasNoAverage() throws {
        let earlier = [session(daysBefore: 1, kcal: nil), session(daysBefore: 2, kcal: 0), session(daysBefore: 3), session(daysBefore: 4)]
        let found = try XCTUnwrap(WorkoutComparison.build(for: session(), among: earlier))
        XCTAssertNil(found.energyKcal, "no energy and zero energy are both unrecorded")
        XCTAssertEqual(found.strain, 40)
        XCTAssertNil(found.steps)
        XCTAssertNil(found.distanceM)
    }

    /// An easy session can score zero, and that is a score.
    func testAZeroEffortCounts() throws {
        let earlier = [session(daysBefore: 1, strain: 0), session(daysBefore: 2, strain: 0), session(daysBefore: 3, strain: 30)]
        XCTAssertEqual(try XCTUnwrap(WorkoutComparison.build(for: session(), among: earlier)).strain, 10)
    }

    /// WHOOP exports glue the words of a sport together.
    func testAnImportedSpellingIsTheSameSport() throws {
        let earlier = [session(daysBefore: 1, sport: "TraditionalStrengthTraining"), session(daysBefore: 2, sport: "traditional strength training"),
                       session(daysBefore: 3, sport: "Traditional Strength Training")]
        XCTAssertEqual(WorkoutComparison.build(for: session(sport: "Traditional Strength Training"), among: earlier)?.sessions, 3)
    }

    /// Activities nobody named can be anything: there is no "this sport" to compare them in.
    func testUnnamedActivitiesAreNotCompared() {
        for name in ["detected", "Activity", "Workout", "Other"] {
            let earlier = (1...4).map { session(daysBefore: Double($0), sport: name) }
            XCTAssertNil(WorkoutComparison.build(for: session(sport: name), among: earlier), name)
        }
    }

    // MARK: - zones

    func testZonesRunFromFiveToZeroAndAddUpToOne() {
        let rows = WorkoutZoneShare.rows(minutes: [10, 20, 30, 0, 0], belowMinutes: 40)
        XCTAssertEqual(rows.map(\.zone), [5, 4, 3, 2, 1, 0])
        XCTAssertEqual(rows.map(\.minutes), [0, 0, 30, 20, 10, 40])
        XCTAssertEqual(rows.map(\.fraction), [0, 0, 0.3, 0.2, 0.1, 0.4])
        XCTAssertEqual(rows.reduce(0) { $0 + $1.fraction }, 1, accuracy: 1e-12)
    }

    /// A WHOOP export says nothing about time under zone 1. Its percentages are of the whole session, so they stay
    /// what WHOOP shows instead of being stretched to fill 100 %.
    func testAnImportGivesFiveRowsWithItsOwnPercentages() {
        let minutes = [31.2, 9.6, 0.6, 0, 0]            // 52, 16 and 1 % of an hour; the other 31 % is not in the file
        let rows = WorkoutZoneShare.rows(minutes: minutes, belowMinutes: nil, of: 60)
        XCTAssertEqual(rows.map(\.zone), [5, 4, 3, 2, 1])
        for (share, expected) in zip(rows.map(\.fraction), [0, 0, 0.01, 0.16, 0.52]) { XCTAssertEqual(share, expected, accuracy: 1e-12) }
    }

    func testNothingCountedGivesNoRows() {
        XCTAssertEqual(WorkoutZoneShare.rows(minutes: [0, 0, 0, 0, 0], belowMinutes: 0), [])
        XCTAssertEqual(WorkoutZoneShare.rows(minutes: [0, 0, 0, 0, 0], belowMinutes: nil), [])
        XCTAssertEqual(WorkoutZoneShare.rows(minutes: [1, 2], belowMinutes: 3), [])
        XCTAssertEqual(WorkoutZoneShare.rows(minutes: [0, 0, 0, 0, 0], belowMinutes: 12).last?.fraction, 1, "a walk spent under zone 1")
    }

    /// Beside sleep durations written "7:46", four minutes and a half must not read as four hours and a half.
    func testASessionLengthAlwaysShowsItsHours() {
        XCTAssertEqual([0, 27, 268, 3_151, 5_400, 36_061, -5].map(ActiveWorkoutClock.full),
                       ["0:00:00", "0:00:27", "0:04:28", "0:52:31", "1:30:00", "10:01:01", "0:00:00"])
    }

    // MARK: - what the strap recorded

    @MainActor private func repository() async throws -> (Repository, WhoopStore) {
        let store = try await WhoopStore.inMemory()
        let repo = Repository(deviceId: Repository.whoopSource)
        repo.setStoreForTesting(store)
        return (repo, store)
    }

    func testTimeUnderZoneOneIsKept() async throws { try await underZoneOne() }
    @MainActor private func underZoneOne() async throws {
        let (repo, store) = try await repository()
        let zones = HRZones.zones(maxHR: 200)           // zone 1 starts at 100
        var streams = Streams()
        // Four minutes under zone 1, two in zone 1, one in zone 5, and ten seconds where the sensor read nothing.
        let bpm = Array(repeating: 80, count: 240) + Array(repeating: 110, count: 120) + Array(repeating: 190, count: 60) + Array(repeating: 0, count: 10)
        streams.hr = bpm.enumerated().map { HRSample(ts: Self.start + $0.offset, bpm: $0.element) }
        _ = try await store.insert(streams, deviceId: Repository.whoopSource)
        let found = await repo.workoutTimeInZone(from: Self.start, to: Self.start + bpm.count, zoneSet: zones)
        let time = try XCTUnwrap(found)
        XCTAssertEqual(time.belowZone1, 240, "a reading of 0 bpm is no reading, not rest")
        XCTAssertEqual(time.seconds, [120, 0, 0, 0, 60])
        let nothing = await repo.workoutTimeInZone(from: Self.start + 50_000, to: Self.start + 51_000, zoneSet: zones)
        XCTAssertNil(nothing)
    }

    /// Two and a quarter hours in, the old read stopped.
    func testALongSessionIsCountedToItsEnd() async throws { try await longSession() }
    @MainActor private func longSession() async throws {
        let (repo, store) = try await repository()
        var streams = Streams()
        streams.hr = (0..<10_800).map { HRSample(ts: Self.start + $0, bpm: $0 < 9_000 ? 110 : 190) }
        _ = try await store.insert(streams, deviceId: Repository.whoopSource)
        let time = await repo.workoutTimeInZone(from: Self.start, to: Self.start + 10_800, zoneSet: HRZones.zones(maxHR: 200))
        XCTAssertEqual(time?.seconds, [9_000, 0, 0, 0, 1_800])
    }

    /// The average stands on the number each of those sessions shows on its own page: the strap's count first.
    func testStepsOfEarlierSessionsComeFromTheStrap() async throws { try await strapSteps() }
    @MainActor private func strapSteps() async throws {
        let (repo, store) = try await repository()
        // The strap counted the first one, which an imported file also describes; only a file knows the second.
        let recorded = session(daysBefore: 1, seconds: 100, steps: 140), fromFile = session(daysBefore: 2, seconds: 100, steps: 777)
        let neither = session(daysBefore: 3, seconds: 100)
        var streams = Streams()
        streams.steps = (0...100).map { StepSample(ts: recorded.startTs + $0, counter: 5_000 + 2 * $0) }
        _ = try await store.insert(streams, deviceId: Repository.whoopSource)
        let found = await repo.withStrapSteps([recorded, fromFile, neither], ticksPerStep: 1.6)
        XCTAssertEqual(found.map(\.steps), [125, 777, nil], "200 ticks at 1.6 per step")
        XCTAssertEqual(found.map(\.startTs), [recorded, fromFile, neither].map(\.startTs))
        let own = await repo.strapSteps(from: recorded.startTs, to: recorded.endTs, ticksPerStep: 1.6)
        XCTAssertEqual(own, 125, "the session's own page states the same number")
    }

    // MARK: - the number that climbs during a session

    /// It is measured against the wearer's own resting heart rate, like the one saved at the end: with the default of 60
    /// it jumped when the session ended.
    func testTheLiveEffortIsTheSavedOne() throws {
        let samples = (0..<2_700).map { HRSample(ts: Self.start + $0, bpm: 105 + ($0 / 60) % 30) }
        func score(_ resting: Int?) -> Double? { AppModel.workoutEffort(samples, maxHR: 190, restingHr: resting, method: .edwards, sex: "male") }
        let measured = try XCTUnwrap(score(48))
        XCTAssertEqual(measured, StrainScorer.strain(samples, maxHR: 190, restingHR: 48, method: .edwards, sex: "male"))
        XCTAssertNotEqual(measured, try XCTUnwrap(score(nil)), "without a measurement it falls back to the default")
        XCTAssertEqual(score(nil), StrainScorer.strain(samples, maxHR: 190, method: .edwards, sex: "male"))
        XCTAssertNil(AppModel.workoutEffort([samples[0]], maxHR: 190, restingHr: 48, method: .edwards, sex: "male"))
    }
}
