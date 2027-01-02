import XCTest
import WhoopProtocol
import WhoopStore
import StrandAnalytics
@testable import Strand

/// A scoring pass keeps a cached night without re-reading it when no new raw row reaches its 54 hours. Read too
/// much and a pass costs seconds again; read too little and a night filled in late keeps its old score. The real
/// engine runs here over a store shaped like a phone's: the 5.0 under its own id, plus the older `my-whoop` row.
@MainActor
final class IntelligenceSpanReuseTests: XCTestCase {
    private let strap = "whoop-5A0"
    private let canonical = "my-whoop"
    /// Past nights with data. Today is a fifth day, scored on every pass.
    private let nights = 4

    // MARK: - What is read again

    func testASyncThatOnlyBringsTodayLeavesEveryPastDayAlone() async throws {
        try await withCleanScoringDefaults {
            let store = try await seededStore()
            let engine = engine(over: store)
            let first = try await pass(engine)
            XCTAssertEqual(first, Pass(nights: .init(fast: 0, full: 4), motion: .init(fast: 0, full: 59), why: "fullCheck=launch"))
            _ = try await pass(engine, asked: true)
            let scores = try await scores(in: store)
            XCTAssertEqual(scores.filter { $0.contains("sleep=nil") }.count, 0, "every seeded night must score: \(scores)")

            _ = try await store.insert(awake(from: today + 60, minutes: 10), deviceId: strap)
            let second = try await pass(engine)
            XCTAssertEqual(second.nights, .init(fast: 4, full: 0))
            XCTAssertEqual(second.motion, .init(fast: 59, full: 0))
            XCTAssertTrue(second.why.hasPrefix("newRows="), second.why)
            let after = try await self.scores(in: store)
            XCTAssertEqual(after, scores)
        }
    }

    /// The rows lie in the filled night's 54 hours and in the next one's, which looks 30 hours back.
    func testANightFilledInLateIsScoredAgainAndNoOther() async throws {
        try await withCleanScoringDefaults {
            let store = try await seededStore()
            let engine = try await settledEngine(over: store)
            let before = try await scores(in: store)

            _ = try await store.insert(sleep(from: night(3) + 4 * 3_600, minutes: 120), deviceId: strap)
            let late = try await pass(engine)
            XCTAssertEqual(late.nights, .init(fast: 2, full: 2))
            XCTAssertEqual(late.motion, .init(fast: 58, full: 1))
            let after = try await scores(in: store)
            let changed = zip(before, after).filter { $0 != $1 }.map(\.0)
            XCTAssertEqual(changed.count, 1, "\(before) became \(after)")
            XCTAssertTrue(changed.first?.hasPrefix(dayKey(3)) ?? false, "\(changed)")

            // The longer night moves the learned sleep need, so the next pass scores every night against it, once.
            _ = try await pass(engine, asked: true)
            _ = try await store.insert(Streams(hr: [HRSample(ts: today + 60, bpm: 60)]), deviceId: strap)
            let settled = try await pass(engine)
            XCTAssertEqual(settled.nights, .init(fast: 4, full: 0))
            XCTAssertEqual(settled.motion, .init(fast: 59, full: 0))
        }
    }

    /// A night is read from 30 hours before its midnight to the midnight that ends it, both included. A motion day is
    /// its own 24 hours.
    func testARowReachesExactlyTheDaysWhoseWindowsHoldIt() async throws {
        try await withCleanScoringDefaults {
            let store = try await seededStore()
            let engine = try await settledEngine(over: store)
            let opens = night(2) - 30 * 3_600
            for (ts, nightsReached, motionReached) in [(today + 1, 0, 0), (today, 1, 0), (opens, 3, 1), (opens - 1, 2, 1)] {
                _ = try await store.insert(Streams(hr: [HRSample(ts: ts, bpm: 60)]), deviceId: strap)
                let got = try await pass(engine)
                XCTAssertEqual(got.nights, .init(fast: 4 - nightsReached, full: nightsReached), "\(ts - today) s from midnight")
                XCTAssertEqual(got.motion, .init(fast: 59 - motionReached, full: motionReached), "\(ts - today) s from midnight")
            }
        }
    }

    /// An offload does not wait for a pass to end. These rows land once the pass has read its nights and before it is
    /// over, so it leaves them out, and the next one has to know.
    func testRowsThatLandDuringAPassAreSeenByTheNext() async throws {
        try await withCleanScoringDefaults {
            let store = try await seededStore()
            let engine = try await settledEngine(over: store)
            let before = try await scores(in: store)
            let run = awake(from: night(2) + 15 * 3_600, minutes: 60, bpm: 150)
            var landing: Task<Void, Error>?
            engine.diagnosticSink = { line, _ in
                guard landing == nil, line.hasPrefix("analyzeRecent dayCache ") else { return }
                landing = Task { _ = try await store.insert(run, deviceId: self.strap) }
            }
            await engine.analyzeRecent(maxDays: nights + 1)
            try await XCTUnwrap(landing).value
            let during = try await scores(in: store)
            XCTAssertEqual(during, before)

            let next = try await pass(engine)
            XCTAssertEqual(next.nights, .init(fast: 2, full: 2))
            let after = try await scores(in: store)
            XCTAssertNotEqual(after, before)
            let fresh = try await seededStore()
            _ = try await fresh.insert(run, deviceId: strap)
            _ = try await settledEngine(over: fresh)
            let expected = try await scores(in: fresh)
            XCTAssertEqual(after, expected)
        }
    }

    // MARK: - When every day is read again

    func testRecalculateReadsEveryDay() async throws {
        try await withCleanScoringDefaults {
            let engine = try await settledEngine(over: try await seededStore())
            let asked = try await pass(engine, asked: true)
            XCTAssertEqual(asked, Pass(nights: .init(fast: 0, full: 4), motion: .init(fast: 0, full: 59), why: "fullCheck=asked"))
        }
    }

    func testEveryDayIsReadSixHoursAfterTheLastTime() async throws {
        try await withCleanScoringDefaults {
            let store = try await seededStore()
            let engine = try await settledEngine(over: store)
            for (hours, expected) in [(5.9, 4), (6.0, 0), (5.9, 4), (-1, 0)] {
                let last = Date(timeIntervalSinceNow: -hours * 3_600)
                engine.provenDays?.fullCheckAt = last
                _ = try await store.insert(Streams(hr: [HRSample(ts: today + nextSecond(), bpm: 60)]), deviceId: strap)
                let got = try await pass(engine)
                XCTAssertEqual(got.nights, .init(fast: expected, full: 4 - expected), "\(hours) h ago")
                if expected == 0 { XCTAssertEqual(got.why, "fullCheck=6h", "\(hours) h ago") }
                let then = try XCTUnwrap(engine.provenDays?.fullCheckAt)
                XCTAssertEqual(then == last, expected == 4, "only a full check restarts the six hours")
            }
        }
    }

    /// The store knows something other than an append happened, not where.
    func testAChangeTheStoreCannotLocateReadsEveryDay() async throws {
        let changes: [(String, (WhoopStore, DeviceRegistryStore) async throws -> Void)] = [
            ("beats claimed by history", { store, _ in _ = try await store.insert(self.beats(of: 2, .whoop5Historical), deviceId: self.strap) }),
            ("another device's data deleted", { store, _ in try await store.deleteAllData(deviceId: self.canonical) }),
            ("source kind", { _, registry in try registry.add(self.device(self.canonical, sourceKind: .fileImport, status: .paired)) }),
            ("another strap made active", { _, registry in try registry.setActive(self.canonical) }),
        ]
        for (label, change) in changes {
            try await withCleanScoringDefaults {
                let store = try await seededStore()
                _ = try await store.insert(beats(of: 2, .whoop5Standard), deviceId: strap)
                let engine = try await settledEngine(over: store)
                try await change(store, DeviceRegistryStore(dbQueue: store.registryWriter))
                _ = try await store.insert(Streams(hr: [HRSample(ts: today + nextSecond(), bpm: 60)]), deviceId: strap)
                let got = try await pass(engine)
                XCTAssertEqual(got, Pass(nights: .init(fast: 0, full: 4), motion: .init(fast: 0, full: 59), why: "fullCheck=rewrite"), label)
            }
        }
    }

    /// A strap can connect, or be made active, after a pass took its mark and before it lists the devices. The earlier
    /// proofs and the mark then describe the registry as it was, so no past day may rest on them, now or next time.
    func testARegistryThatChangesAsAPassStartsReadsEveryDayAndProvesNone() async throws {
        try await withCleanScoringDefaults {
            let store = try await seededStore()
            let registry = DeviceRegistryStore(dbQueue: store.registryWriter)
            let engine = try await settledEngine(over: store)
            _ = try await store.insert(Streams(hr: [HRSample(ts: today + 60, bpm: 60)]), deviceId: strap)
            let torn = try await pass(engine) { line in
                // Logged between the two reads.
                if line.hasPrefix("re-score: trigger=") { try? registry.setActive(self.canonical) }
            }
            XCTAssertEqual(torn, Pass(nights: .init(fast: 0, full: 4), motion: .init(fast: 0, full: 59), why: "fullCheck=changed"))

            // Back as it was, so that both marks hold the same registry.
            try registry.setActive(strap)
            _ = try await store.insert(Streams(hr: [HRSample(ts: today + 61, bpm: 60)]), deviceId: strap)
            let next = try await pass(engine)
            XCTAssertEqual(next.nights, .init(fast: 0, full: 4))
            XCTAssertEqual(next.motion, .init(fast: 0, full: 59))
            XCTAssertTrue(next.why.hasPrefix("newRows="), next.why)
        }
    }

    // MARK: - What a proof rests on besides the rows

    /// Assigning a day to a device writes no raw row, and moves that day's owner whatever the rows say.
    func testADayAssignedToAnotherDeviceIsReadAgain() async throws {
        try await withCleanScoringDefaults {
            let store = try await seededStore()
            let registry = DeviceRegistryStore(dbQueue: store.registryWriter)
            _ = try await store.insert(sleep(from: night(3) + 3_600, minutes: 93, bpm: 60), deviceId: canonical)
            let engine = try await settledEngine(over: store)
            let before = try await scores(in: store)
            for (owner, label) in [(canonical, "assigned"), (strap, "assigned back")] {
                try registry.setDayOwner(day: dayKey(3), deviceId: owner, locked: true)
                _ = try await store.insert(Streams(hr: [HRSample(ts: today + nextSecond(), bpm: 60)]), deviceId: strap)
                let got = try await pass(engine)
                XCTAssertEqual(got.nights, .init(fast: 3, full: 1), label)
                XCTAssertEqual(got.motion, .init(fast: 58, full: 1), label)
                let after = try await scores(in: store)
                XCTAssertEqual(after != before, owner == canonical, "\(label): \(after)")

                _ = try await store.insert(Streams(hr: [HRSample(ts: today + nextSecond(), bpm: 60)]), deviceId: strap)
                let unchanged = try await pass(engine)
                XCTAssertEqual(unchanged.nights, .init(fast: 4, full: 0), label)
                XCTAssertEqual(unchanged.motion, .init(fast: 59, full: 0), label)
            }
        }
    }

    /// The Workouts test mode adds a trace to each scored night, so it is part of a night's key.
    func testSwitchingTheWorkoutTestModeReadsEveryNight() async throws {
        try await withCleanScoringDefaults {
            defer { TestCentre.deactivate(.workouts) }
            let store = try await seededStore()
            let engine = try await settledEngine(over: store)
            TestCentre.activate(.workouts)
            _ = try await store.insert(Streams(hr: [HRSample(ts: today + 60, bpm: 60)]), deviceId: strap)
            let got = try await pass(engine)
            XCTAssertEqual(got.nights, .init(fast: 0, full: 4))
            XCTAssertEqual(got.motion, .init(fast: 59, full: 0), "the motion fold has no trace")
        }
    }

    /// A 4.0's skin scale is learned from every night's samples, so rows outside a night can still move it.
    func testAFourPointZeroNightIsAlwaysRead() async throws {
        try await withCleanScoringDefaults {
            let store = try await seededStore(model: "4.0")
            let engine = try await settledEngine(over: store)
            _ = try await store.insert(Streams(hr: [HRSample(ts: today + 60, bpm: 60)]), deviceId: strap)
            let got = try await pass(engine)
            XCTAssertEqual(got.nights, .init(fast: 0, full: 4))
            XCTAssertEqual(got.motion, .init(fast: 59, full: 0))
        }
    }

    /// On a locked phone a read can fail and count as "nothing there". The night is then scored on a guess, and the
    /// next pass must be free to correct it.
    func testAPassThatCouldNotReadTheOwnerProvesNothing() async throws {
        try await withCleanScoringDefaults {
            let store = try await seededStore()
            let engine = try await settledEngine(over: store)
            try await store.renameTableForTest("dayOwnership", to: "unreadable")
            _ = try await pass(engine, asked: true)
            try await store.renameTableForTest("unreadable", to: "dayOwnership")
            _ = try await store.insert(Streams(hr: [HRSample(ts: today + 60, bpm: 60)]), deviceId: strap)
            let next = try await pass(engine)
            XCTAssertEqual(next.nights, .init(fast: 0, full: 4))
            XCTAssertEqual(next.motion, .init(fast: 0, full: 59))
            _ = try await store.insert(Streams(hr: [HRSample(ts: today + 61, bpm: 60)]), deviceId: strap)
            let afterThat = try await pass(engine)
            XCTAssertEqual(afterThat.nights, .init(fast: 4, full: 0))
            XCTAssertEqual(afterThat.motion, .init(fast: 59, full: 0))
        }
    }

    /// Scores that cannot be stored end the pass before the motion days have had their turn. The nights were read, and
    /// nothing has been added since.
    func testAPassCutShortProvesOnlyWhatItRead() async throws {
        try await withCleanScoringDefaults {
            let store = try await seededStore()
            let engine = try await settledEngine(over: store)
            _ = try await store.insert(Streams(hr: [HRSample(ts: today + 60, bpm: 60)]), deviceId: strap)
            try await store.renameTableForTest("dailyMetric", to: "unreadable")
            var stopped = false
            engine.diagnosticSink = { line, _ in stopped = stopped || line.contains("daily persistence failed") }
            await engine.analyzeRecent(maxDays: nights + 1, skipIfUnchanged: true)
            XCTAssertTrue(stopped)
            try await store.renameTableForTest("unreadable", to: "dailyMetric")
            let next = try await pass(engine)
            XCTAssertEqual(next, Pass(nights: .init(fast: 4, full: 0), motion: .init(fast: 0, full: 59), why: "newRows=none"))
        }
    }

    func testAnOwnerChoiceReportsAFailedRead() async throws {
        let store = try await seededStore()
        let registry = DeviceRegistryStore(dbQueue: store.registryWriter)
        let both = try registry.all()
        func choice(among devices: [PairedDevice]) async -> (owner: String, sure: Bool) {
            let got = await IntelligenceEngine.resolveDayOwnerExplained(
                day: dayKey(1), from: night(1), to: today, store: store, devices: devices, activeId: strap,
                registry: registry, fallbackDeviceId: canonical)
            return (got.owner, got.sure)
        }
        // Two straps are compared by their rows; a single one is only asked whether it has any.
        let lists = [both, both.filter { $0.id == strap }]
        for devices in lists {
            let read = await choice(among: devices)
            XCTAssertEqual(read.owner, strap)
            XCTAssertTrue(read.sure)
        }
        try await store.renameTableForTest("hrSample", to: "unreadable")
        for devices in lists {
            let guessed = await choice(among: devices)
            XCTAssertEqual(guessed.owner, canonical)
            XCTAssertFalse(guessed.sure, "\(devices.count) straps")
        }
    }

    /// The motion days are read last, so a file that becomes unreadable mid-pass can spoil them alone. Their old
    /// folds stay cached, and must not pass for current.
    func testAMotionDayThatCouldNotBeReadIsNotProven() async throws {
        try await withCleanScoringDefaults {
            let store = try await seededStore()
            let engine = try await settledEngine(over: store)
            var locking: Task<Void, Error>?
            engine.diagnosticSink = { line, _ in
                guard locking == nil, line.hasPrefix("analyzeRecent dayCache ") else { return }
                locking = Task { try await store.renameTableForTest("gravitySample", to: "unreadable") }
            }
            await engine.analyzeRecent(maxDays: nights + 1)
            try await XCTUnwrap(locking).value
            try await store.renameTableForTest("unreadable", to: "gravitySample")
            _ = try await store.insert(Streams(hr: [HRSample(ts: today + 60, bpm: 60)]), deviceId: strap)
            let next = try await pass(engine)
            XCTAssertEqual(next.nights, .init(fast: 4, full: 0))
            XCTAssertEqual(next.motion, .init(fast: 0, full: 59))
        }
    }

    // MARK: - The same scores as reading everything

    /// Two stores take the same random changes. One engine may leave days alone; the other forgets its proofs before
    /// every pass, which is how the engine worked before it kept any. Nothing they compute may differ.
    func testScoresNeverDifferFromAnEngineThatReadsEveryNight() async throws {
        var fast = 0, full = 0
        for seed in 0..<2 {
            try await withCleanScoringDefaults {
                var rng = Seeded(state: UInt64(seed) &* 7_919 &+ 1)
                let stores = [try await seededStore(), try await seededStore()]
                let engines = [try await settledEngine(over: stores[0]), try await settledEngine(over: stores[1])]
                for round in 0..<12 {
                    let changes = (0..<Int.random(in: 1...3, using: &rng)).map { _ in randomChange(&rng) }
                    var outcome: [[String]] = []
                    for (index, store) in stores.enumerated() {
                        for change in changes {
                            try await change.apply(store, DeviceRegistryStore(dbQueue: store.registryWriter))
                        }
                        if index == 1 { engines[index].provenDays = nil }
                        // Shared by both engines, and the two stores have the same fingerprint.
                        UserDefaults.standard.removeObject(forKey: "noop.analyzeWatermark")
                        UserDefaults.standard.removeObject(forKey: "analyzeRecent.stepsMotionCache.v1")
                        let got = try await pass(engines[index], mayHeal: true)
                        if index == 0 { fast += got.nights.fast; full += got.nights.full } else { XCTAssertEqual(got.nights.fast, 0) }
                        outcome.append(try await everythingComputed(in: store, by: engines[index]))
                    }
                    XCTAssertEqual(outcome[0], outcome[1], "seed \(seed), round \(round): \(changes.map(\.name))")
                }
            }
        }
        XCTAssertGreaterThan(fast, 20, "nights left alone of \(fast + full)")
        XCTAssertGreaterThan(full, 20, "nights read again of \(fast + full)")
    }

    // MARK: - The rule, and the log line

    func testADayIsLeftAloneWhileItsProofStandsAndNoNewRowReachesIt() {
        let day = ProvenDays.Day(window: 100...200, assignedOwner: nil, switches: "a")
        let table: [(CachedDayCheck, ProvenDays.Day?, Bool)] = [
            (.reached(by: nil), day, true),
            (.reached(by: 0...99), day, true), (.reached(by: 201...300), day, true),
            (.reached(by: 0...100), day, false), (.reached(by: 200...300), day, false),
            (.reached(by: 140...150), day, false), (.reached(by: 0...300), day, false),
            (.reached(by: nil), nil, false),
            (.reached(by: nil), .init(window: 100...201, assignedOwner: nil, switches: "a"), false),
            (.reached(by: nil), .init(window: 100...200, assignedOwner: "ring", switches: "a"), false),
            (.reached(by: nil), .init(window: 100...200, assignedOwner: nil, switches: "b"), false),
            (.all(.launch), day, false), (.all(.asked), day, false),
        ]
        for (check, proof, expected) in table {
            XCTAssertEqual(check.leavesAlone(day, provenAs: proof), expected, "\(check), \(String(describing: proof))")
        }
    }

    func testTheLogLineSaysHowManyDaysWereReadAndWhy() {
        let nights = CachedDayCheck.Count(fast: 19, full: 1), motion = CachedDayCheck.Count(fast: 57, full: 2)
        let night = 1_798_412_400...1_798_440_900      // 27 Dec 23:00 to 28 Dec 06:55 UTC
        XCTAssertEqual(CachedDayCheck.reached(by: night).logLine(nights: nights, motion: motion, offsetSec: 3_600),
                       "analyzeRecent spanReuse nights fast=19 full=1 motion fast=57 full=2 newRows=12-28 00:00..12-28 07:55")
        XCTAssertEqual(CachedDayCheck.reached(by: nil).logLine(nights: nights, motion: motion, offsetSec: 0),
                       "analyzeRecent spanReuse nights fast=19 full=1 motion fast=57 full=2 newRows=none")
        XCTAssertEqual(CachedDayCheck.all(.launch).logLine(nights: nights, motion: motion, offsetSec: 0),
                       "analyzeRecent spanReuse nights fast=19 full=1 motion fast=57 full=2 fullCheck=launch")
    }

    // MARK: - Fixture

    private struct Pass: Equatable {
        var nights: CachedDayCheck.Count
        var motion: CachedDayCheck.Count
        var why: String
    }

    private var offset: Int { TimeZone.current.secondsFromGMT() }
    private var today: Int { IntelligenceEngine.midnightLocal(Int(Date().timeIntervalSince1970), offsetSec: offset) }
    private func night(_ daysAgo: Int) -> Int { today - daysAgo * 86_400 }
    private func dayKey(_ daysAgo: Int) -> String { AnalyticsEngine.dayString(night(daysAgo), offsetSec: offset) }

    /// A second of today no test has used, so the row is new.
    private var used = 600
    private func nextSecond() -> Int { used += 1; return used }

    /// Moving about, a sample every ten seconds.
    private func awake(from: Int, minutes: Int, bpm: Int = 85) -> Streams {
        let at = Array(stride(from: from, to: from + minutes * 60, by: 10))
        return Streams(hr: at.map { HRSample(ts: $0, bpm: bpm + $0 / 60 % 7) },
                       gravity: at.map { GravitySample(ts: $0, x: $0 % 20 == 0 ? 0.7 : 0, y: 0, z: $0 % 20 == 0 ? 0.7 : 1) })
    }

    /// Lying still, with a quarter of an hour of moving about on either side. Without it the stager reads two nights
    /// and the empty day between them as one.
    private func sleep(from: Int, minutes: Int, bpm: Int = 50) -> Streams {
        let at = Array(stride(from: from, to: from + minutes * 60, by: 10))
        let before = awake(from: from - 900, minutes: 15), after = awake(from: from + minutes * 60, minutes: 15)
        return Streams(hr: before.hr + at.map { HRSample(ts: $0, bpm: bpm + $0 / 60 % 3) } + after.hr,
                       gravity: before.gravity + at.map { GravitySample(ts: $0, x: 0, y: 0, z: 1) } + after.gravity)
    }

    private func beats(of daysAgo: Int, _ channel: RRSourceChannel) -> Streams {
        let from = night(daysAgo) + 3_600
        return Streams(rr: (0..<1_800).map { RRInterval(ts: from + $0, rrMs: $0.isMultiple(of: 2) ? 1_020 : 980, srcChannel: channel) })
    }

    private func device(_ id: String, model: String = "5.0 MG", sourceKind: SourceKind = .liveBLE, status: DeviceStatus) -> PairedDevice {
        PairedDevice(id: id, brand: "WHOOP", model: model, sourceKind: sourceKind, capabilities: [.hr, .hrv], status: status,
                     addedAt: id == canonical ? 1 : 2, lastSeenAt: 2)
    }

    /// An hour and a half of sleep on each past night, under the strap's own id.
    private func seededStore(model: String = "5.0 MG") async throws -> WhoopStore {
        let store = try await WhoopStore.inMemory()
        let registry = DeviceRegistryStore(dbQueue: store.registryWriter)
        try registry.remove(canonical)
        try registry.add(device(canonical, model: model, status: .paired))
        try registry.add(device(strap, model: model, status: .active))
        for daysAgo in 1...nights {
            _ = try await store.insert(sleep(from: night(daysAgo) + 3_600, minutes: 90 + daysAgo), deviceId: strap)
        }
        return store
    }

    private func engine(over store: WhoopStore) -> IntelligenceEngine {
        let repo = Repository(deviceId: canonical)
        repo.setStoreForTesting(store)
        return IntelligenceEngine(repo: repo, profile: ProfileStore(), deviceId: canonical)
    }

    /// An engine past its first two passes. The first banks the nights; the second scores them again, once, against
    /// the sleep need learned from them.
    private func settledEngine(over store: WhoopStore) async throws -> IntelligenceEngine {
        let engine = engine(over: store)
        for _ in 0..<2 { _ = try await pass(engine, asked: true) }
        return engine
    }

    /// One pass as a finished sync asks for it, or as "Recalculate" does, and what it says it read. Healing a
    /// duplicate night makes the engine run a second one by itself.
    private func pass(_ engine: IntelligenceEngine, asked: Bool = false, mayHeal: Bool = false,
                      line: UInt = #line, onLog: @escaping (String) -> Void = { _ in }) async throws -> Pass {
        var log: [String] = []
        engine.diagnosticSink = { text, _ in log.append(text); onLog(text) }
        await engine.analyzeRecent(maxDays: nights + 1, skipIfUnchanged: !asked)
        try await engine.waitUntilIdleForTest()
        engine.diagnosticSink = nil
        let lines = log.filter { $0.hasPrefix("analyzeRecent spanReuse ") }
        XCTAssertTrue(lines.count == 1 || (mayHeal && lines.count == 2), "\(log)", line: line)
        let words = lines.first?.split(separator: " ", maxSplits: 8).map(String.init) ?? []
        guard words.count == 9 else { XCTFail("\(lines)", line: line); return Pass(nights: .init(), motion: .init(), why: "") }
        func number(_ word: String) -> Int { Int(word.split(separator: "=").last ?? "") ?? -1 }
        return Pass(nights: .init(fast: number(words[3]), full: number(words[4])),
                    motion: .init(fast: number(words[6]), full: number(words[7])), why: words[8])
    }

    /// The stored scores of the past nights, oldest first.
    private func scores(in store: WhoopStore) async throws -> [String] {
        try await store.dailyMetrics(deviceId: canonical + "-noop", from: dayKey(nights), to: dayKey(1)).map {
            "\($0.day) sleep=\($0.totalSleepMin.map { "\($0)" } ?? "nil") rhr=\($0.restingHr ?? -1) hrv=\($0.avgHrv ?? -1) strain=\($0.strain ?? -1)"
        }
    }

    /// All a pass stores or publishes about the past nights. Today is left out: it is scored up to the second the
    /// pass runs, and the two engines take turns.
    private func everythingComputed(in store: WhoopStore, by engine: IntelligenceEngine) async throws -> [String] {
        let days = try await store.dailyMetrics(deviceId: canonical + "-noop", from: dayKey(nights), to: dayKey(1))
        let sleeps = try await store.sleepSessions(deviceId: canonical + "-noop", from: night(nights + 2), to: today, limit: 100)
        let steps = try await store.metricSeries(deviceId: canonical + "-noop", from: dayKey(nights), to: dayKey(1))
        let published = engine.results.filter { $0.day < dayKey(0) }.map {
            "\($0.day) \($0.recovery ?? -1) \($0.strain ?? -1) \($0.sleepMin ?? -1) \($0.hrv ?? -1) \($0.rhr ?? -1)"
        }
        return days.map { "\($0)" } + sleeps.filter { $0.endTs < today }.map { "\($0)" } + steps.map { "\($0)" } + published
    }

    // MARK: - Random changes

    private struct Change {
        let name: String
        let apply: (WhoopStore, DeviceRegistryStore) async throws -> Void
    }

    private func randomChange(_ rng: inout Seeded) -> Change {
        let id = Int.random(in: 0..<4, using: &rng) == 0 ? canonical : strap
        let daysAgo = Int.random(in: 1...nights, using: &rng)
        let minute = Int.random(in: 0..<600, using: &rng), minutes = Int.random(in: 5...150, using: &rng)
        switch Int.random(in: 0..<20, using: &rng) {
        case 0..<9:
            let live = awake(from: today + minute * 60, minutes: 5)
            return Change(name: "today, \(id)") { store, _ in _ = try await store.insert(live, deviceId: id) }
        case 9..<14:
            let late = sleep(from: night(daysAgo) + minute * 60, minutes: minutes)
            return Change(name: "\(daysAgo) days ago filled in, \(id)") { store, _ in _ = try await store.insert(late, deviceId: id) }
        case 14:
            let live = beats(of: daysAgo, .whoop5Standard)
            return Change(name: "live beats \(daysAgo) days ago") { store, _ in _ = try await store.insert(live, deviceId: self.strap) }
        case 15:
            let history = beats(of: daysAgo, .whoop5Historical)
            return Change(name: "history claims beats \(daysAgo) days ago") { store, _ in _ = try await store.insert(history, deviceId: self.strap) }
        case 16:
            let day = dayKey(daysAgo)
            return Change(name: "\(day) assigned to \(id)") { _, registry in try registry.setDayOwner(day: day, deviceId: id, locked: true) }
        case 17:
            return Change(name: "\(id) made active") { _, registry in try registry.setActive(id) }
        case 18:
            let more = (1...nights).map { sleep(from: night($0) + 3_600, minutes: 120 + minutes) }
            return Change(name: "\(id) deleted, then synced again") { store, _ in
                try await store.deleteAllData(deviceId: id)
                for night in more { _ = try await store.insert(night, deviceId: id) }
            }
        default:
            // Enough days to turn motion into steps, for the one day the phone did not count.
            let counted = (2...nights).map {
                AppleDaily(day: dayKey($0), steps: 4_000 + 500 * $0, activeKcal: nil, basalKcal: nil, vo2max: nil, avgHr: nil,
                           maxHr: nil, walkingHr: nil, weightKg: nil)
            }
            return Change(name: "phone steps imported") { store, _ in
                _ = try await store.upsertAppleDaily(counted, deviceId: Repository.appleHealthSource)
            }
        }
    }

    private struct Seeded: RandomNumberGenerator {
        var state: UInt64
        mutating func next() -> UInt64 {
            state &+= 0x9E37_79B9_7F4A_7C15
            var z = state
            z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
            z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
            return z ^ (z >> 31)
        }
    }
}
