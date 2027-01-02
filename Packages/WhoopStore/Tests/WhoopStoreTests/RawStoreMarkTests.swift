import XCTest
import GRDB
import WhoopProtocol
@testable import WhoopStore

/// The question a scoring pass asks before it leaves a cached night alone: which seconds did the rows added since
/// my last look cover? A wrong answer hides new data until the next full check, so every change that is not a
/// plain append has to come back as "cannot tell".
final class RawStoreMarkTests: XCTestCase {
    private let strap = "whoop-5A0"
    private let ring = "oura-1"

    private enum Answer: Equatable {
        case cannotTell
        case nothingAdded
        case rows(ClosedRange<Int>)
    }

    /// What the store says about `change`.
    private func answer(_ store: WhoopStore, _ change: () async throws -> Void) async throws -> Answer {
        let before = try await store.rawStoreMark()
        try await change()
        let after = try await store.rawStoreMark()
        return try await answer(store, since: before, to: after)
    }

    private func answer(_ store: WhoopStore, since old: RawStoreMark, to new: RawStoreMark) async throws -> Answer {
        switch try await store.appendedSpan(since: old, to: new) {
        case .none: return .cannotTell
        case .some(.none): return .nothingAdded
        case .some(.some(let span)): return .rows(span)
        }
    }

    private func device(_ id: String, brand: String = "WHOOP", model: String = "5.0 MG", sourceKind: SourceKind = .liveBLE,
                        status: DeviceStatus = .paired, addedAt: Int = 10) -> PairedDevice {
        PairedDevice(id: id, brand: brand, model: model, sourceKind: sourceKind, capabilities: [.hr], status: status,
                     addedAt: addedAt, lastSeenAt: 10)
    }

    /// Two straps with a few rows in every raw table. The strap's beats already carry its transport label.
    private func seeded() async throws -> WhoopStore {
        let store = try await WhoopStore.inMemory()
        try devices(of: store).add(device(strap))
        for id in ["my-whoop", strap] { _ = try await store.insert(allStreams(at: 1_000), deviceId: id) }
        return store
    }

    private func devices(of store: WhoopStore) -> DeviceRegistryStore { DeviceRegistryStore(dbQueue: store.registryWriter) }

    /// One commit per raw table, two rows each, 300 s apart.
    private func oneCommitPerTable(at ts: Int) -> [(table: RawStoreMark.Table, streams: Streams)] {
        let at = [ts, ts + 300]
        return [
            (.hr, Streams(hr: at.map { HRSample(ts: $0, bpm: 60) })),
            (.ppgHr, Streams(ppgHr: at.map { PpgHrSample(ts: $0 + 1, bpm: 62, conf: 0.9) })),
            (.rr, Streams(rr: at.map { RRInterval(ts: $0, rrMs: 810, srcChannel: .whoop5Historical) })),
            (.resp, Streams(resp: at.map { RespSample(ts: $0, raw: 12) })),
            (.spo2, Streams(spo2: at.map { SpO2Sample(ts: $0, red: 100, ir: 200) })),
            (.gravity, Streams(gravity: at.map { GravitySample(ts: $0, x: 0, y: 0, z: 1) })),
            (.steps, Streams(steps: at.map { StepSample(ts: $0, counter: 7) })),
            (.skinTemp, Streams(skinTemp: at.map { SkinTempSample(ts: $0, raw: 3_300) })),
            (.sleepState, Streams(sleepState: at.map { SleepStateSample(ts: $0, state: 2) })),
            (.event, Streams(events: at.map { WhoopEvent(ts: $0, kind: "WRIST_OFF", payload: [:]) })),
        ]
    }

    private func allStreams(at ts: Int) -> Streams {
        var all = Streams()
        for commit in oneCommitPerTable(at: ts) {
            all.hr += commit.streams.hr; all.ppgHr += commit.streams.ppgHr; all.rr += commit.streams.rr
            all.resp += commit.streams.resp; all.spo2 += commit.streams.spo2; all.gravity += commit.streams.gravity
            all.steps += commit.streams.steps; all.skinTemp += commit.streams.skinTemp
            all.sleepState += commit.streams.sleepState; all.events += commit.streams.events
        }
        return all
    }

    // MARK: - Plain appends

    /// A table missing from the mark would let its rows arrive unseen, so each one is committed on its own.
    func testTheSpanCoversTheRowsAddedToEveryRawTable() async throws {
        let store = try await seeded()
        let commits = oneCommitPerTable(at: 5_000)
        XCTAssertEqual(Set(commits.map(\.table)), Set(RawStoreMark.Table.allCases))
        for (table, streams) in commits {
            let shift = table == .ppgHr ? 1 : 0
            let got = try await answer(store) { _ = try await store.insert(streams, deviceId: strap) }
            XCTAssertEqual(got, .rows((5_000 + shift)...(5_300 + shift)), table.rawValue)
        }
    }

    func testTheSpanReachesFromTheOldestNewRowToTheNewestOnAnyDevice() async throws {
        let store = try await seeded()
        let got = try await answer(store) {
            _ = try await store.insert(Streams(gravity: [GravitySample(ts: 9_000, x: 0, y: 0, z: 1)]), deviceId: strap)
            _ = try await store.insert(Streams(hr: [HRSample(ts: 40, bpm: 60)]), deviceId: "my-whoop")
        }
        XCTAssertEqual(got, .rows(40...9_000))
    }

    func testReOffloadedRowsAddNothing() async throws {
        let store = try await seeded()
        let again = allStreams(at: 1_000)
        let got = try await answer(store) { _ = try await store.insert(again, deviceId: strap) }
        XCTAssertEqual(got, .nothingAdded)
    }

    /// Scores, sleep sessions and the registry fields nobody scores from change on every pass and every connect.
    func testWritesThatScoringNeverReadsAddNothing() async throws {
        let store = try await seeded()
        let registry = devices(of: store)
        let got = try await answer(store) {
            _ = try await store.upsertDailyMetrics([DailyMetric(day: "2026-12-01", totalSleepMin: 400, efficiency: 0.9,
                deepMin: 90, remMin: 90, lightMin: 220, disturbances: 0, restingHr: 50, avgHrv: 60, recovery: 70,
                strain: 10, exerciseCount: 0)], deviceId: strap)
            try registry.touchLastSeen(strap, at: 99_999)
            try registry.rename(strap, nickname: "Left wrist")
            try registry.setPeripheralId(strap, peripheralId: "AA-BB")
        }
        XCTAssertEqual(got, .nothingAdded)
    }

    /// Rows that land while a pass is reading belong to the next pass, which starts from the same second mark.
    func testRowsAddedAfterTheSecondMarkAreLeftForTheNextOne() async throws {
        let store = try await seeded()
        let first = try await store.rawStoreMark()
        _ = try await store.insert(allStreams(at: 5_000), deviceId: strap)
        let second = try await store.rawStoreMark()
        _ = try await store.insert(allStreams(at: 8_000), deviceId: strap)
        let third = try await store.rawStoreMark()
        let earlier = try await answer(store, since: first, to: second)
        let later = try await answer(store, since: second, to: third)
        XCTAssertEqual(earlier, .rows(5_000...5_301))
        XCTAssertEqual(later, .rows(8_000...8_301))
    }

    // MARK: - Beats whose label changes

    /// History claiming a beat that live streaming stored first adds no row, yet the night is read from another
    /// transport from then on.
    func testAStoredBeatThatChangesTransportCannotBeLocated() async throws {
        let changes: [(from: RRSourceChannel?, to: RRSourceChannel)] = [
            (nil, .whoop5Historical), (.whoop5Realtime, .whoop5Historical), (.whoop5Standard, .whoop5Historical),
            (nil, .whoop5Standard), (.whoop5Realtime, .whoop5Standard), (nil, .whoop4Historical),
        ]
        for (from, to) in changes {
            let store = try await seeded()
            let beat = { (channel: RRSourceChannel?) in Streams(rr: [RRInterval(ts: 7_000, rrMs: 905, srcChannel: channel)]) }
            _ = try await store.insert(beat(from), deviceId: strap)
            let got = try await answer(store) {
                let inserted = try await store.insert(beat(to), deviceId: strap)
                XCTAssertEqual(inserted.rr, 0)
            }
            XCTAssertEqual(got, .cannotTell, "\(String(describing: from)) to \(to)")
        }
    }

    /// A 500 ms beat is a filler only when the same second's heart rate says so, and that rate can land later.
    func testAStoredBeatFlaggedAsFillCannotBeLocated() async throws {
        let store = try await seeded()
        let fill = Streams(rr: [RRInterval(ts: 7_000, rrMs: 500, srcChannel: .whoop5Historical)])
        _ = try await store.insert(fill, deviceId: strap)
        let rate = try await answer(store) {
            _ = try await store.insert(Streams(hr: [HRSample(ts: 7_000, bpm: 55)]), deviceId: strap)
        }
        XCTAssertEqual(rate, .rows(7_000...7_000))
        let flagged = try await answer(store) { _ = try await store.insert(fill, deviceId: strap) }
        XCTAssertEqual(flagged, .cannotTell)
    }

    /// The ordinary case with live beats on: a beat arrives live, then history claims it, both since the last pass.
    /// The row is new to that pass either way, so its span is enough.
    func testANewBeatMayChangeLabelBeforeAnyoneLooked() async throws {
        let store = try await seeded()
        let got = try await answer(store) {
            _ = try await store.insert(Streams(rr: [RRInterval(ts: 7_000, rrMs: 905, srcChannel: .whoop5Standard)]), deviceId: strap)
            _ = try await store.insert(Streams(rr: [RRInterval(ts: 7_000, rrMs: 905, srcChannel: .whoop5Historical)]), deviceId: strap)
        }
        XCTAssertEqual(got, .rows(7_000...7_000))
    }

    /// The first beat with a transport label switches how EVERY night of that strap is read, not only its own.
    func testAStrapsFirstLabelledBeatCannotBeLocated() async throws {
        for channel in [RRSourceChannel.whoop5Historical, .whoop5Realtime, .whoop5Standard, .whoop4Historical] {
            let store = try await seeded()
            func beat(_ ts: Int) -> Streams { Streams(rr: [RRInterval(ts: ts, rrMs: 905, srcChannel: channel)]) }
            _ = try await store.insert(Streams(rr: [RRInterval(ts: 6_000, rrMs: 905)]), deviceId: "new-strap")
            let first = try await answer(store) { _ = try await store.insert(beat(7_000), deviceId: "new-strap") }
            XCTAssertEqual(first, .cannotTell, "\(channel)")
            let second = try await answer(store) { _ = try await store.insert(beat(7_100), deviceId: "new-strap") }
            XCTAssertEqual(second, .rows(7_100...7_100), "\(channel)")
        }
    }

    /// The two strap generations have separate read rules, so a label of one says nothing about the other.
    func testAFourPointZeroLabelDoesNotStandInForAFivePointZeroOne() async throws {
        let store = try await seeded()
        _ = try await store.insert(Streams(rr: [RRInterval(ts: 6_000, rrMs: 905, srcChannel: .whoop4Historical)]), deviceId: "old-id")
        let got = try await answer(store) {
            _ = try await store.insert(Streams(rr: [RRInterval(ts: 7_000, rrMs: 905, srcChannel: .whoop5Historical)]), deviceId: "old-id")
        }
        XCTAssertEqual(got, .cannotTell)
    }

    // MARK: - Rows deleted or moved

    func testDeletingADevicesDataCannotBeLocated() async throws {
        let store = try await seeded()
        let got = try await answer(store) { try await store.deleteAllData(deviceId: "my-whoop") }
        XCTAssertEqual(got, .cannotTell)
    }

    /// Only motion, stored under older rowids than the strap's: no highest rowid, heart-rate count or beat moves.
    func testDeletingADeviceWithoutHeartRateCannotBeLocated() async throws {
        let store = try await seeded()
        _ = try await store.insert(Streams(gravity: [GravitySample(ts: 2_000, x: 0, y: 0, z: 1)]), deviceId: ring)
        _ = try await store.insert(allStreams(at: 5_000), deviceId: strap)
        let got = try await answer(store) { try await store.deleteAllData(deviceId: ring) }
        XCTAssertEqual(got, .cannotTell)
    }

    /// "Delete this strap's data", then a sync brings back more than was deleted, all before the next pass. SQLite
    /// hands the freed rowids out again, so the store looks like it only grew.
    func testRowsStoredOverDeletedOnesCannotBeLocated() async throws {
        let store = try await WhoopStore.inMemory()
        _ = try await store.insert(allStreams(at: 1_000), deviceId: "my-whoop")
        let got = try await answer(store) {
            try await store.deleteAllData(deviceId: "my-whoop")
            for ts in [5_000, 6_000, 7_000] { _ = try await store.insert(allStreams(at: ts), deviceId: "my-whoop") }
        }
        XCTAssertEqual(got, .cannotTell)
    }

    /// The delete lands after the pass took its mark, and a live row takes the freed rowid. Listing the rows added
    /// between the marks would then name that second, not the one the pass has to know about.
    func testADeleteAfterTheSecondMarkCannotBeLocated() async throws {
        let store = try await seeded()
        let first = try await store.rawStoreMark()
        _ = try await store.insert(Streams(gravity: [GravitySample(ts: 5_000, x: 0, y: 0, z: 1)]), deviceId: ring)
        let second = try await store.rawStoreMark()
        try await store.deleteAllData(deviceId: ring)
        _ = try await store.insert(Streams(gravity: [GravitySample(ts: 9_000, x: 0, y: 0, z: 1)]), deviceId: strap)
        let got = try await answer(store, since: first, to: second)
        XCTAssertEqual(got, .cannotTell)
    }

    /// Adoption moves a strap's rows to its serial id. Paired again before the next pass, the registry reads exactly
    /// as it did, so it cannot be what gives the move away.
    func testAdoptingASerialIdCannotBeLocated() async throws {
        for serialIsKnown in [false, true] {
            let store = try await seeded()
            let registry = devices(of: store)
            if serialIsKnown { try registry.add(device("whoop-serial", addedAt: 20)) }
            let before = try registry.all()
            let got = try await answer(store) {
                try registry.adoptSerialIdentity(from: strap, to: "whoop-serial")
                if !serialIsKnown { try registry.remove("whoop-serial") }
                for old in before { try registry.add(old) }
            }
            XCTAssertEqual(try registry.all(), before)
            XCTAssertEqual(got, .cannotTell, "serial id already paired: \(serialIsKnown)")
        }
    }

    func testPurgingImplausibleTimestampsCannotBeLocated() async throws {
        let now = 1_790_000_000
        let store = try await WhoopStore.inMemory()
        _ = try await store.insert(Streams(gravity: [GravitySample(ts: now + 400 * 86_400, x: 0, y: 0, z: 1)]), deviceId: ring)
        _ = try await store.insert(allStreams(at: now - 5_000), deviceId: strap)
        let purge = try await answer(store) {
            let healed = try await store.healImplausibleTimestamps(now: now, todayLocalDayKey: "2026-09-21")
            XCTAssertEqual(healed.rawRowsDeleted, 1)
        }
        XCTAssertEqual(purge, .cannotTell)
        let clean = try await answer(store) {
            _ = try await store.healImplausibleTimestamps(now: now, todayLocalDayKey: "2026-09-21")
        }
        XCTAssertEqual(clean, .nothingAdded, "a purge that found nothing must not cost a full check")
    }

    /// Every operation that deletes raw rows reports it. Should a new one forget, the rows themselves still tell in
    /// the common cases: the newest row gone, one of the new rows gone, or an old heart-rate row gone.
    func testAnUnreportedDeleteIsStillNoticed() async throws {
        for (label, delete) in [("newest", "DELETE FROM gravitySample WHERE ts = 1300 AND deviceId = 'whoop-5A0'"),
                                ("one of the new ones", "DELETE FROM gravitySample WHERE ts = 5000"),
                                ("an old heart rate", "DELETE FROM hrSample WHERE ts = 1000")] {
            let store = try await seeded()
            let got = try await answer(store) {
                if label != "newest" { _ = try await store.insert(allStreams(at: 5_000), deviceId: strap) }
                try await store.registryWriter.write { db in try db.execute(sql: delete) }
            }
            XCTAssertEqual(got, .cannotTell, label)
        }
    }

    // MARK: - The device registry

    /// Every field the day-owner choice or a scoring read looks at. A night's owner can change with no new row.
    func testARegistryChangeThatCanMoveADaysOwnerCannotBeLocated() async throws {
        let changes: [(String, (DeviceRegistryStore, PairedDevice) throws -> Void)] = [
            ("a device added", { registry, _ in try registry.add(self.device("another", addedAt: 30)) }),
            ("a device removed", { registry, old in try registry.remove(old.id) }),
            ("brand", { registry, old in var d = old; d.brand = "Oura"; try registry.add(d) }),
            ("model", { registry, old in try registry.setModel(old.id, model: "4.0") }),
            ("active", { registry, old in try registry.setActive(old.id) }),
            ("archived", { registry, old in try registry.archive(old.id) }),
            ("source kind", { registry, old in var d = old; d.sourceKind = .fileImport; try registry.add(d) }),
        ]
        for (label, change) in changes {
            let store = try await seeded()
            let registry = devices(of: store)
            let old = try XCTUnwrap(registry.all().first { $0.id == strap })
            let got = try await answer(store) { try change(registry, old) }
            XCTAssertEqual(got, .cannotTell, label)
        }
    }

    /// Two straps of equal rank: the one paired first wins a day both cover. Forgetting and re-pairing it leaves
    /// the same ids, brands, models and statuses, in the other order.
    func testAChangeOfPairingOrderCannotBeLocated() async throws {
        let store = try await seeded()
        let registry = devices(of: store)
        try registry.add(device("whoop-B", addedAt: 20))
        let before = try registry.all().map(\.id)
        let got = try await answer(store) {
            try registry.remove(strap)
            try registry.add(device(strap, addedAt: 30))
        }
        let after = try registry.all().map(\.id)
        XCTAssertEqual(before.sorted(), after.sorted())
        XCTAssertNotEqual(before, after)
        XCTAssertEqual(got, .cannotTell)
    }

    /// A pass lists the devices after it took its mark, and a strap can connect in between. A difference missed is a
    /// night kept under the wrong registry; one that is not there costs a full check on every pass.
    func testTheDeviceListMatchesTheMarkUntilSomethingScoringReadsChanges() async throws {
        let odd = "o'brien; \"x\""
        func paired(brand: String = "Pol'ar", sourceKind: SourceKind = .liveBLE, addedAt: Int = 20) -> PairedDevice {
            device(odd, brand: brand, model: "H:10", sourceKind: sourceKind, addedAt: addedAt)
        }
        let changes: [(String, matches: Bool, (DeviceRegistryStore) throws -> Void)] = [
            ("nothing", true, { _ in }),
            ("seen again, renamed", true, { try $0.touchLastSeen(odd, at: 99); try $0.rename(odd, nickname: "Bob's") }),
            ("id", false, { try $0.adoptSerialIdentity(from: odd, to: "o'brien; 'x'") }),
            ("brand", false, { try $0.add(paired(brand: "Polar")) }),
            ("model", false, { try $0.setModel(odd, model: "H'10") }),
            ("status", false, { try $0.archive(odd) }),
            ("source kind", false, { try $0.add(paired(sourceKind: .fileImport)) }),
            ("pairing order", false, { try $0.remove(odd); try $0.add(paired(addedAt: 5)) }),
            // At the end of the list, where nothing else moves.
            ("one more", false, { try $0.add(self.device("another", addedAt: 4_000_000_000)) }),
            ("one less", false, { try $0.remove("my-whoop") }),
        ]
        for (label, matches, change) in changes {
            let store = try await seeded()
            let registry = devices(of: store)
            // Paired in the same second as the next one, by a newer build that knows more kinds than `all()` does here.
            try registry.add(device("newer", addedAt: 20))
            try await store.registryWriter.write { db in
                try db.execute(sql: "UPDATE pairedDevice SET sourceKind = 'newKind', status = 'newStatus' WHERE id = 'newer'")
            }
            try registry.add(paired())
            let mark = try await store.rawStoreMark()
            try change(registry)
            XCTAssertEqual(mark.matchesRegistry(try registry.all()), matches, label)
        }
    }

    // MARK: - Another store

    /// Rowids mean nothing in another file, and a restore can put one where this one was.
    func testAMarkFromAnotherOpenStoreCannotBeCompared() async throws {
        let one = try await seeded(), other = try await seeded()
        let old = try await one.rawStoreMark(), new = try await other.rawStoreMark()
        let got = try await answer(other, since: old, to: new)
        XCTAssertEqual(got, .cannotTell)
        let foreign = try await answer(one, since: new, to: new)
        XCTAssertEqual(foreign, .cannotTell, "neither mark is this store's")
    }

    // MARK: - The fingerprint built from the mark

    /// `analysisFingerprint` is persisted as the "nothing new" watermark. A string that changed for unchanged data
    /// would cost every install a full re-score; one that stopped moving would leave nights unscored.
    func testTheFingerprintStringIsTheOneTheOldStatementProduced() async throws {
        var rng = SplitMixInTest(seed: 0x5AFE)
        for round in 0..<12 {
            let store = try await WhoopStore.inMemory()
            if round > 0 {
                try await store.seedFingerprintRowsInTest(rng: &rng, base: 1_790_000_000, beats: 40 * round * round)
                try await store.seedOtherStreamsInTest(rng: &rng, base: 1_790_000_000, rows: 30 * round)
                try devices(of: store).add(device("o'brien; \"x\"", brand: "Pol'ar", model: "H:10", addedAt: round))
            }
            let expected = try await store.oldAnalysisFingerprintInTest()
            let composed = try await store.analysisFingerprint()
            let mark = try await store.rawStoreMark()
            XCTAssertEqual(composed, expected, "round \(round)")
            XCTAssertEqual(mark.analysisFingerprint, expected, "round \(round)")
        }
    }

    /// Agreement proves little if the fixture leaves a figure at zero.
    func testTheFingerprintFixtureMovesEveryFigure() async throws {
        var rng = SplitMixInTest(seed: 0x5AFE)
        let store = try await WhoopStore.inMemory()
        try await store.seedFingerprintRowsInTest(rng: &rng, base: 1_790_000_000, beats: 2_000)
        try await store.seedOtherStreamsInTest(rng: &rng, base: 1_790_000_000, rows: 60)
        let fingerprint = try await store.oldAnalysisFingerprintInTest()
        for zero in ["|h0:", "|p0|", "|r0|", "|x0|", "|g0|", "|s0|", "|e0|", "|o0|", "|t0|", "|z0|", "|w50|", "|w70|",
                     "|tagged0|", "|w4history0|"] {
            XCTAssertFalse(fingerprint.contains(zero), "\(zero) in \(fingerprint)")
        }
    }
}

extension WhoopStore {
    /// Rows for the streams `seedFingerprintRowsInTest` leaves out, on three device ids.
    func seedOtherStreamsInTest(rng: inout SplitMixInTest, base: Int, rows: Int) async throws {
        for id in ["my-whoop", "ring", "Ω-strap"] {
            var s = Streams()
            for _ in 0..<rows {
                let ts = base + Int(rng.next() % 200_000)
                switch rng.next() % 7 {
                case 0: s.hr.append(HRSample(ts: ts, bpm: 60))
                case 1: s.ppgHr.append(PpgHrSample(ts: ts, bpm: 61, conf: 0.8))
                case 2: s.resp.append(RespSample(ts: ts, raw: 3))
                case 3: s.spo2.append(SpO2Sample(ts: ts, red: 1, ir: 2))
                case 4: s.steps.append(StepSample(ts: ts, counter: 4))
                case 5: s.skinTemp.append(SkinTempSample(ts: ts, raw: 3_300))
                default: s.sleepState.append(SleepStateSample(ts: ts, state: 1))
                }
            }
            _ = try await insert(s, deviceId: id)
        }
    }

    /// The statement `analysisFingerprint()` ran before it was built from a mark, verbatim, composed the same way.
    func oldAnalysisFingerprintInTest() throws -> String {
        try syncRead { db in
            guard let row = try Row.fetchOne(db, sql: """
                SELECT
                  (SELECT COUNT(*) FROM hrSample) AS hc,
                  (SELECT COALESCE(MAX(ts), 0) FROM hrSample) AS hm,
                  (SELECT COALESCE(MAX(rowid), 0) FROM ppgHrSample) AS p,
                  (SELECT COALESCE(MAX(rowid), 0) FROM rrInterval) AS r,
                  (SELECT COUNT(*) FROM rrInterval WHERE srcChannel = 5
                     AND (tsSuspect IS NULL OR tsSuspect <> 1)) AS w5,
                  (SELECT COUNT(*) FROM rrInterval WHERE srcChannel = 7
                     AND (tsSuspect IS NULL OR tsSuspect <> 1)) AS w7,
                  (SELECT COUNT(*) FROM rrInterval WHERE srcChannel IN (5, 6, 7)) AS w5tagged,
                  (SELECT COUNT(*) FROM rrInterval WHERE srcChannel = 8) AS w4history,
                  (SELECT COALESCE(GROUP_CONCAT(identity, ';'), '') FROM
                    (SELECT QUOTE(id) || ':' || QUOTE(brand) || ':' || QUOTE(model) || ':' || QUOTE(status) AS identity
                     FROM pairedDevice ORDER BY id)) AS registry,
                  (SELECT COALESCE(MAX(rowid), 0) FROM respSample) AS x,
                  (SELECT COALESCE(MAX(rowid), 0) FROM gravitySample) AS g,
                  (SELECT COALESCE(MAX(rowid), 0) FROM sleepStateSample) AS s,
                  (SELECT COALESCE(MAX(rowid), 0) FROM event) AS e,
                  (SELECT COALESCE(MAX(rowid), 0) FROM spo2Sample) AS o,
                  (SELECT COALESCE(MAX(rowid), 0) FROM skinTempSample) AS t,
                  (SELECT COALESCE(MAX(rowid), 0) FROM stepSample) AS z
                """) else { return "" }
            let hc: Int = row["hc"], hm: Int = row["hm"]
            let keys = ["p", "r", "x", "g", "s", "e", "o", "t", "z"]
            let tails = keys.map { key -> String in
                let frontier: Int = row[key]
                return key + String(frontier)
            }
            let historyCount: Int = row["w5"]
            let registry: String = row["registry"]
            return "v5|h\(hc):\(hm)|" + tails.joined(separator: "|")
                + "|w5\(historyCount)|w7\(row["w7"] as Int)|tagged\(row["w5tagged"] as Int)"
                + "|w4history\(row["w4history"] as Int)|registry\(registry)"
        }
    }
}
