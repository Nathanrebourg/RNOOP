import XCTest
import GRDB
import WhoopProtocol
@testable import WhoopStore

/// `RawStoreMarkTests` covers the changes someone thought of. This looks for the rest: 10,000 random writes over 50
/// stores, with a scoring pass's question asked every few of them.
///
/// The witness is the database itself. Triggers log each raw row as it is stored, changed or removed, so a span has
/// one right answer: from the first logged second to the last. On a sample of the questions, the reads a score is
/// made from are also compared before and after, for every night the span leaves alone.
///
/// Several writes can fall between two questions on purpose. Deleting a strap's data and syncing it again looks like
/// a store that only grew, and is invisible to a test that asks after each write.
final class RawStoreMarkFuzzTests: XCTestCase {
    private static let day = 86_400
    private static let nights = 6
    private static let base = 1_790_000_000 / day * day
    private static let ids = ["my-whoop", "whoop-5A0", "oura-1"]

    private struct Tally {
        var writes = 0, questions = 0, spans = 0, nothingAdded = 0, cannotTell = 0
        var nightsReadBack = 0
    }

    func testTheSpanIsExactlyWhatChangedAcrossTenThousandRandomWrites() async throws {
        var tally = Tally()
        for seed in 0..<50 { try await run(seed: seed, writes: 200, into: &tally) }
        print("RawStoreMark fuzz: \(tally)")
        XCTAssertEqual(tally.writes, 10_000)
        // Answering "cannot tell" every time would pass everything above.
        XCTAssertGreaterThan(tally.spans, tally.questions / 3)
        XCTAssertGreaterThan(tally.cannotTell, tally.questions / 10)
        XCTAssertGreaterThan(tally.nothingAdded, 0)
        XCTAssertGreaterThan(tally.nightsReadBack, 0)
    }

    private func run(seed: Int, writes: Int, into tally: inout Tally) async throws {
        var rng = SplitMixInTest(seed: UInt64(seed) &* 7_919 &+ 1)
        let store = try await WhoopStore.inMemory()
        try await store.logRawChangesInTest()
        for night in 0..<Self.nights {
            try await insert(rows: 12, from: Self.base + night * Self.day + 3_600, id: Self.ids[night % 2], store, &rng)
        }
        _ = try await store.takeRawChangesInTest()
        var mark = try await store.rawStoreMark()
        var rules = try await store.readRulesInTest()
        var left = writes
        while left > 0 {
            let sampled = Int.random(in: 0..<30, using: &rng) == 0 ? Self.ids[Int.random(in: 0..<Self.ids.count, using: &rng)] : nil
            var before: [String] = []
            if let sampled { before = try await inputs(of: store, deviceId: sampled) }
            let burst = min(left, Int.random(in: 1...5, using: &rng))
            for _ in 0..<burst { try await write(to: store, &rng) }
            left -= burst
            let next = try await store.rawStoreMark()
            let nextRules = try await store.readRulesInTest()
            let log = try await store.takeRawChangesInTest()
            let answer = try await store.appendedSpan(since: mark, to: next)
            let place = "seed \(seed), \(writes - left) writes in"
            if let span = answer {
                XCTAssertEqual(span, log.span, place)
                XCTAssertEqual(nextRules, rules, "\(place): every night may read differently now")
                XCTAssertFalse(log.removed, place)
                if span == nil { tally.nothingAdded += 1 } else { tally.spans += 1 }
                if let sampled {
                    let after = try await inputs(of: store, deviceId: sampled)
                    for night in 0..<Self.nights where !(span.map { $0.overlaps(Self.window(night)) } ?? false) {
                        XCTAssertEqual(after[night], before[night], "\(place), night \(night) of \(sampled)")
                        tally.nightsReadBack += 1
                    }
                }
            } else {
                // Rows only ever stored, and read by the same rules, are what the span is for.
                XCTAssertTrue(log.changed || nextRules != rules || next.rewrites != mark.rewrites, "\(place): needless full check")
                tally.cannotTell += 1
            }
            tally.writes += burst
            tally.questions += 1
            mark = next
            rules = nextRules
        }
    }

    /// The 54 hours a night is scored from.
    private static func window(_ night: Int) -> ClosedRange<Int> {
        (base + night * day - 30 * 3_600)...(base + (night + 1) * day)
    }

    /// What each night's score is made from on one device: the raw rows, the beats left once the read rules have
    /// chosen a transport, and the two fingerprints a full check compares.
    private func inputs(of store: WhoopStore, deviceId id: String) async throws -> [String] {
        var nights: [String] = []
        for night in 0..<Self.nights {
            let from = Self.window(night).lowerBound, to = Self.window(night).upperBound
            let rows = try await store.rawRowsInTest(deviceId: id, from: from, to: to)
            let beats = try await store.rrIntervals(deviceId: id, from: from, to: to, limit: 10_000)
            let hr = try await store.hrFingerprint(deviceId: id, from: from, to: to)
            let others = try await store.dayStreamFingerprint(deviceId: id, from: from, to: to)
            nights.append("\(rows) \(beats) \(hr) \(others)")
        }
        return nights
    }

    // MARK: - Writes

    private func write(to store: WhoopStore, _ rng: inout SplitMixInTest) async throws {
        let registry = DeviceRegistryStore(dbQueue: store.registryWriter)
        let id = Self.ids[Int.random(in: 0..<Self.ids.count, using: &rng)]
        let someNight = Self.base + Int.random(in: 0..<Self.nights, using: &rng) * Self.day
        switch Int.random(in: 0..<100, using: &rng) {
        case 0..<40:        // live rows, or the newest end of an offload
            let now = Self.base + Self.nights * Self.day + Int.random(in: 0..<40_000, using: &rng)
            try await insert(rows: Int.random(in: 1...8, using: &rng), from: now, id: id, store, &rng)
        case 40..<65:       // an old night filled in late
            let late = someNight + Int.random(in: 0..<80_000, using: &rng)
            try await insert(rows: Int.random(in: 1...8, using: &rng), from: late, id: id, store, &rng)
        case 65..<85:       // the same seconds again: duplicates, and beats claimed by a better transport
            try await insert(rows: 12, from: someNight + 3_600, id: id, store, &rng)
        case 85..<87:
            try await store.deleteAllData(deviceId: id)
        case 87..<89:       // a strap's data deleted, then more of it synced back than was there
            try await store.deleteAllData(deviceId: id)
            for night in 0..<Self.nights {
                try await insert(rows: 40, from: Self.base + night * Self.day + 3_600, id: id, store, &rng)
            }
        case 89..<91:       // a wandering clock's rows, and later the purge
            try await insert(rows: 3, from: Self.base + 400 * Self.day, id: id, store, &rng)
        case 91..<93:
            _ = try await store.healImplausibleTimestamps(now: Self.base + 10 * Self.day, todayLocalDayKey: "2026-10-01")
        case 93:
            _ = try registry.adoptSerialIdentity(from: "whoop-5A0", to: "my-whoop")
        case 94:
            try registry.setModel("my-whoop", model: ["WHOOP", "5.0 MG", "4.0"][Int.random(in: 0..<3, using: &rng)])
        case 95..<97:       // paired, or paired again: which of two straps comes first may flip
            try registry.remove("whoop-5A0")
            try registry.add(PairedDevice(id: "whoop-5A0", brand: "WHOOP", model: "5.0 MG",
                                          sourceKind: Bool.random(using: &rng) ? .liveBLE : .fileImport, capabilities: [.hr],
                                          status: .paired, addedAt: Int.random(in: 1...2, using: &rng) * 1_800_000_000,
                                          lastSeenAt: 1))
        default:            // a strap reconnects
            try registry.touchLastSeen("my-whoop", at: Int.random(in: 1..<1_000, using: &rng))
        }
    }

    /// Rows for a random choice of streams, about one a minute. A second's values depend on the second alone, so
    /// writing the same minutes twice is a re-offload.
    private func insert(rows: Int, from: Int, id: String, _ store: WhoopStore, _ rng: inout SplitMixInTest) async throws {
        let channels: [RRSourceChannel?] = [nil, .greenQuality, .whoop5Historical, .whoop5Realtime, .whoop5Standard,
                                            .whoop4Historical, .whoop4Realtime]
        let at = (0..<rows).map { from + $0 * 61 }
        var s = Streams()
        if Bool.random(using: &rng) { s.hr = at.map { HRSample(ts: $0, bpm: 60 + $0 % 80) } }
        if Bool.random(using: &rng) {
            let channel = channels[Int.random(in: 0..<channels.count, using: &rng)]
            s.rr = at.map { RRInterval(ts: $0, rrMs: $0 % 3 == 0 ? 500 : 800 + $0 % 90, srcChannel: channel) }
        }
        if Bool.random(using: &rng) { s.gravity = at.map { GravitySample(ts: $0, x: 0, y: Double($0 % 5), z: 1) } }
        switch Int.random(in: 0..<14, using: &rng) {
        case 0: s.steps = at.map { StepSample(ts: $0, counter: $0 % 65_536) }
        case 1: s.skinTemp = at.map { SkinTempSample(ts: $0, raw: 3_300 + $0 % 7) }
        case 2: s.sleepState = at.map { SleepStateSample(ts: $0, state: $0 % 4) }
        case 3: s.resp = at.map { RespSample(ts: $0, raw: $0 % 11) }
        case 4: s.spo2 = at.map { SpO2Sample(ts: $0, red: $0 % 13, ir: 5) }
        case 5: s.ppgHr = at.map { PpgHrSample(ts: $0, bpm: 61, conf: 0.5) }
        case 6: s.events = at.map { WhoopEvent(ts: $0, kind: "WRIST_OFF", payload: [:]) }
        default: break
        }
        _ = try await store.insert(s, deviceId: id)
    }
}

extension SplitMixInTest: RandomNumberGenerator {}

extension WhoopStore {
    /// From here on, note the second of every raw row stored, changed or removed.
    func logRawChangesInTest() throws {
        try syncWrite { db in
            try db.execute(sql: "CREATE TABLE changeLogInTest (kind TEXT NOT NULL, ts INTEGER NOT NULL)")
            for table in RawStoreMark.Table.allCases.map(\.rawValue) {
                for (event, row) in [("INSERT", "NEW"), ("UPDATE", "OLD"), ("DELETE", "OLD")] {
                    try db.execute(sql: """
                        CREATE TRIGGER \(table)\(event)InTest AFTER \(event) ON \(table)
                        BEGIN INSERT INTO changeLogInTest VALUES ('\(event)', \(row).ts); END
                        """)
                }
            }
        }
    }

    /// What was logged since the last call. `changed` covers stored rows that were altered or removed.
    func takeRawChangesInTest() throws -> (span: ClosedRange<Int>?, changed: Bool, removed: Bool) {
        try syncWrite { db in
            let row = try Row.fetchOne(db, sql: """
                SELECT MIN(ts) AS lo, MAX(ts) AS hi, COALESCE(MAX(kind <> 'INSERT'), 0) AS changed,
                       COALESCE(MAX(kind = 'DELETE'), 0) AS removed FROM changeLogInTest
                """)
            try db.execute(sql: "DELETE FROM changeLogInTest")
            guard let row, let lo: Int = row["lo"], let hi: Int = row["hi"] else { return (nil, false, false) }
            return (lo...hi, row["changed"], row["removed"])
        }
    }

    /// What decides HOW a night is read, whatever its rows: the registry as the owner choice sees it, and which
    /// devices have any beat labelled by a 5.0 transport or by 4.0 history.
    func readRulesInTest() throws -> [String] {
        let devices = try DeviceRegistryStore(dbQueue: dbWriter).all()
            .map { "\($0.id) \($0.brand) \($0.model) \($0.status) \($0.sourceKind)" }
        return try devices + syncRead { db in
            try String.fetchAll(db, sql: """
                SELECT DISTINCT deviceId || ' ' || (srcChannel = 8) FROM rrInterval WHERE srcChannel IN (5, 6, 7, 8) ORDER BY 1
                """)
        }
    }

    /// Every stored value of one device's raw rows in a window, as one string.
    func rawRowsInTest(deviceId: String, from: Int, to: Int) throws -> String {
        try syncRead { db in
            try RawStoreMark.Table.allCases.map { table in
                let columns = try db.columns(in: table.rawValue).map { "QUOTE(\"\($0.name)\")" }.joined(separator: " || ':' || ")
                let rows = try String.fetchAll(db, sql: "SELECT \(columns) FROM \(table.rawValue) WHERE deviceId = ? AND ts >= ? AND ts <= ? ORDER BY 1",
                                               arguments: [deviceId, from, to])
                return rows.joined(separator: ",")
            }.joined(separator: "|")
        }
    }
}
