import XCTest
import Foundation
import WhoopProtocol
@testable import Strand

/// Pins the durable manual-workout codec (#529): the persist -> rehydrate round-trip that lets a
/// manually-started session survive iOS killing the app mid-session so it can still be ended and saved.
/// Pure + `UserDefaults`-backed, mirroring the Android `ActiveWorkoutPersistenceTest` case for case.
final class ActiveWorkoutPersistenceTests: XCTestCase {

    private func sample(_ ts: Int, _ bpm: Int) -> HRSample { HRSample(ts: ts, bpm: bpm) }

    private func snapshot(
        startSec: Int = 1_700_000_000,
        sport: String = "Tennis",
        samples: [HRSample] = [HRSample(ts: 1_700_000_001, bpm: 120), HRSample(ts: 1_700_000_061, bpm: 145)],
        avgHr: Int = 133,
        peakHr: Int = 145,
        liveStrain: Double = 8.4,
        pausedAtSec: Int? = nil,
        pausedDurationSec: Int? = nil
    ) -> ActiveWorkoutPersistence.Snapshot {
        ActiveWorkoutPersistence.Snapshot(startSec: startSec, sport: sport, samples: samples,
                                          avgHr: avgHr, peakHr: peakHr, liveStrain: liveStrain,
                                          pausedAtSec: pausedAtSec, pausedDurationSec: pausedDurationSec)
    }

    /// A throwaway, isolated defaults suite so the test never touches the real store.
    private func freshDefaults() -> UserDefaults {
        let name = "test.activeWorkout.\(UUID().uuidString)"
        let d = UserDefaults(suiteName: name)!
        d.removePersistentDomain(forName: name)
        return d
    }

    // MARK: - pure codec round-trip

    func testEncodeDecodeRoundTripsEveryField() {
        let original = snapshot(pausedAtSec: 1_700_000_120, pausedDurationSec: 45)
        let decoded = ActiveWorkoutPersistence.decode(ActiveWorkoutPersistence.encode(original))
        XCTAssertEqual(decoded, original)
    }

    func testRoundTripWithNoSamples() {
        // A session that started but hasn't captured a sample yet (strap not streaming) must still
        // persist + rehydrate — otherwise a kill right after Start loses the start time.
        let decoded = ActiveWorkoutPersistence.decode(
            ActiveWorkoutPersistence.encode(snapshot(samples: [], avgHr: 0, peakHr: 0, liveStrain: 0)))
        XCTAssertNotNil(decoded)
        XCTAssertTrue(decoded!.samples.isEmpty)
        XCTAssertEqual(decoded!.startSec, 1_700_000_000)
        XCTAssertEqual(decoded!.sport, "Tennis")
    }

    func testRoundTripSportNameWithSpacesPreserved() {
        let decoded = ActiveWorkoutPersistence.decode(
            ActiveWorkoutPersistence.encode(snapshot(sport: "Traditional Strength Training")))
        XCTAssertEqual(decoded!.sport, "Traditional Strength Training")
    }

    // MARK: - UserDefaults store / load / clear

    func testStoreLoadClearRoundTrip() {
        let defaults = freshDefaults()
        XCTAssertNil(ActiveWorkoutPersistence.load(from: defaults))   // nothing yet
        let snap = snapshot()
        ActiveWorkoutPersistence.store(snap, into: defaults)
        XCTAssertEqual(ActiveWorkoutPersistence.load(from: defaults), snap)
        // Ending the session clears it — a relaunch then rehydrates nothing.
        ActiveWorkoutPersistence.clear(from: defaults)
        XCTAssertNil(ActiveWorkoutPersistence.load(from: defaults))
    }

    func testStoreOverwritesPreviousSnapshot() {
        // Each captured sample re-stores; the latest write wins (mirrors the per-sample persist).
        let defaults = freshDefaults()
        ActiveWorkoutPersistence.store(snapshot(samples: [sample(1_700_000_001, 120)], avgHr: 120, peakHr: 120),
                                       into: defaults)
        let later = snapshot(samples: [sample(1_700_000_001, 120), sample(1_700_000_061, 150)],
                             avgHr: 135, peakHr: 150, liveStrain: 9.1)
        ActiveWorkoutPersistence.store(later, into: defaults)
        XCTAssertEqual(ActiveWorkoutPersistence.load(from: defaults), later)
    }

    // MARK: - honest failure (no revived bogus card)

    func testDecodeNilOrEmptyIsNil() {
        XCTAssertNil(ActiveWorkoutPersistence.decode(nil))
        XCTAssertNil(ActiveWorkoutPersistence.decode(Data()))
    }

    func testDecodeGarbageIsNil() {
        XCTAssertNil(ActiveWorkoutPersistence.decode(Data("not json".utf8)))
        XCTAssertNil(ActiveWorkoutPersistence.decode(Data("{\"unexpected\":1}".utf8)))
    }

    func testDecodeRejectsNonPositiveStart() {
        let bad = snapshot(startSec: 0)
        XCTAssertNil(ActiveWorkoutPersistence.decode(ActiveWorkoutPersistence.encode(bad)))
    }

    // MARK: - bound-checked untrusted samples

    func testDecodeDropsOutOfRangeSamples() {
        // A corrupt blob with a bpm=0, bpm=400, and ts<=0 sample — only the in-range one survives.
        let dirty = snapshot(samples: [
            sample(1_700_000_001, 150),   // good
            sample(1_700_000_002, 0),     // bpm 0 — rejected
            sample(1_700_000_003, 400),   // bpm out of range — rejected
            sample(0, 120),               // ts <= 0 — rejected
        ])
        let decoded = ActiveWorkoutPersistence.decode(ActiveWorkoutPersistence.encode(dirty))
        XCTAssertEqual(decoded?.samples, [sample(1_700_000_001, 150)])
    }

    func testDecodeClampsNegativeDerivedStats() {
        let dirty = snapshot(samples: [], avgHr: -5, peakHr: -9, liveStrain: -3)
        let decoded = ActiveWorkoutPersistence.decode(ActiveWorkoutPersistence.encode(dirty))
        XCTAssertNotNil(decoded)
        XCTAssertEqual(decoded!.avgHr, 0)
        XCTAssertEqual(decoded!.peakHr, 0)
        XCTAssertEqual(decoded!.liveStrain, 0, accuracy: 1e-9)
    }

    func testDecodePreservesAbsentPauseDurationAndClampsPresentNegative() {
        let absent = snapshot()
        XCTAssertNil(ActiveWorkoutPersistence.decode(ActiveWorkoutPersistence.encode(absent))?.pausedDurationSec)

        var negative = snapshot()
        negative.pausedDurationSec = -5
        XCTAssertEqual(
            ActiveWorkoutPersistence.decode(ActiveWorkoutPersistence.encode(negative))?.pausedDurationSec,
            0
        )
    }

    // MARK: - the per-sample writer (encodes off the main actor)

    private func longSession(_ seconds: Int) -> ActiveWorkoutPersistence.Snapshot {
        snapshot(samples: (0..<seconds).map { sample(1_700_000_000 + $0, 120) })
    }

    @MainActor func testSamplesStoredSoonEndWithTheNewestOne() async {
        let defaults = freshDefaults()
        let writer = ActiveWorkoutWriter(defaults: defaults)
        for seconds in 1...50 { writer.storeSoon(longSession(seconds)) }
        await writer.work?.value
        XCTAssertEqual(ActiveWorkoutPersistence.load(from: defaults), longSession(50))
        XCTAssertNil(writer.work, "nothing left to write")
    }

    /// Ending a workout while its last sample is still being encoded must not bring the session back: the next
    /// launch would show a finished workout as running.
    @MainActor func testEndingTheSessionWinsOverASampleStillBeingEncoded() async {
        let defaults = freshDefaults()
        let writer = ActiveWorkoutWriter(defaults: defaults)
        writer.storeNow(longSession(1))
        writer.storeSoon(longSession(5_000))
        let work = writer.work
        await Task.yield()                 // let the encoding start
        writer.storeSoon(longSession(5_001))
        writer.clear()
        XCTAssertNil(ActiveWorkoutPersistence.load(from: defaults))
        await work?.value
        XCTAssertNil(ActiveWorkoutPersistence.load(from: defaults), "a late sample revived the session")

        // The writer is reusable: the next workout is stored as usual.
        writer.storeSoon(longSession(2))
        await writer.work?.value
        XCTAssertEqual(ActiveWorkoutPersistence.load(from: defaults), longSession(2))
    }

    /// Pausing stores at once; an older sample that finishes encoding afterwards must not undo it.
    @MainActor func testAPauseIsNotOverwrittenByAnOlderSample() async {
        let defaults = freshDefaults()
        let writer = ActiveWorkoutWriter(defaults: defaults)
        writer.storeSoon(longSession(5_000))
        let work = writer.work
        await Task.yield()
        let paused = snapshot(pausedAtSec: 1_700_000_120)
        writer.storeNow(paused)
        XCTAssertEqual(ActiveWorkoutPersistence.load(from: defaults), paused, "stored before returning")
        await work?.value
        XCTAssertEqual(ActiveWorkoutPersistence.load(from: defaults), paused)
    }
}
