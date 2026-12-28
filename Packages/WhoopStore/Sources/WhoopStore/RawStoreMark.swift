import GRDB

/// Where the raw tables stood at one moment. Two marks say which seconds the rows added in between cover
/// (`WhoopStore.appendedSpan`), so a scoring pass can leave alone every cached night those seconds miss instead of
/// counting ten streams over each night's 54 hours to learn that nothing moved. On a 2.5 GB store that recount took
/// 3 s of every pass, however little a sync had brought.
///
/// The raw tables only grow in normal use: a new row takes the next rowid and a stored row keeps its values. Every
/// other field is here to notice an exception. In memory only: a mark is never stored and only ever compared with
/// another from the same open store. Android still recounts each night, so there is no Kotlin twin.
public struct RawStoreMark: Equatable, Sendable {
    /// The raw tables a score is read from. A table missing here could gain rows without anyone noticing.
    enum Table: String, CaseIterable, Sendable {
        case hr = "hrSample", ppgHr = "ppgHrSample", rr = "rrInterval", resp = "respSample", spo2 = "spo2Sample"
        case gravity = "gravitySample", steps = "stepSample", skinTemp = "skinTempSample"
        case sleepState = "sleepStateSample", event
    }

    /// What can change on a stored beat: the transport it is credited to, and whether scoring skips it.
    struct BeatLabel: Hashable, Sendable {
        let channel: Int?
        let suspect: Int?
    }

    /// The open store this was read from. Rowids mean nothing in another file.
    let instance: String
    /// `WhoopStore.rawRewritesCursor`: how often raw rows were deleted, or moved to another device id.
    let rewrites: Int
    /// The highest rowid of each table; 0 when it is empty.
    let frontiers: [Table: Int]
    let hrCount: Int
    let hrMaxTs: Int
    /// Beats per label. A relabelled beat adds no row, but always leaves one count for another: a label only ever
    /// moves up (unlabelled, live, standard, history), and a beat is only ever flagged, so moves cannot cancel out.
    let beats: [BeatLabel: Int]
    /// Id, brand, model and status of every paired device, spelled as the fingerprint spells them.
    let registry: String
    /// The paired devices as `DeviceRegistryStore.all()` returns them.
    let devices: [PairedDevice]

    /// The string `WhoopStore.analysisFingerprint()` returns. It is stored as the "nothing new" watermark, so it
    /// must stay byte for byte what earlier builds wrote.
    public var analysisFingerprint: String {
        func top(_ table: Table) -> Int { frontiers[table, default: 0] }
        func count(_ channels: Set<Int>, skippingSuspects: Bool = false) -> Int {
            beats.reduce(0) { total, entry in
                guard let channel = entry.key.channel, channels.contains(channel),
                      !(skippingSuspects && entry.key.suspect == 1) else { return total }
                return total + entry.value
            }
        }
        let rows = "p\(top(.ppgHr))|r\(top(.rr))|x\(top(.resp))|g\(top(.gravity))|s\(top(.sleepState))"
            + "|e\(top(.event))|o\(top(.spo2))|t\(top(.skinTemp))|z\(top(.steps))"
        let labels = "w5\(count([5], skippingSuspects: true))|w7\(count([7], skippingSuspects: true))"
            + "|tagged\(count([5, 6, 7]))|w4history\(count([8]))"
        return "v5|h\(hrCount):\(hrMaxTs)|\(rows)|\(labels)|registry\(registry)"
    }

    /// Whether `devices`, as `DeviceRegistryStore.all()` returned them, are the registry this mark was read with, in
    /// everything the day-owner choice and scoring look at. Their order counts: it decides between two straps of
    /// equal rank. A new name or a reconnect does not.
    public func matchesRegistry(_ devices: [PairedDevice]) -> Bool {
        self.devices.elementsEqual(devices) {
            ($0.id, $0.brand, $0.model, $0.status, $0.sourceKind) == ($1.id, $1.brand, $1.model, $1.status, $1.sourceKind)
        }
    }
}

extension WhoopStore {
    /// Counts the times raw rows were deleted or moved to another device id. SQLite hands out freed rowids again,
    /// so deleting a strap's data and syncing it back leaves tables that look as if they had only grown.
    static let rawRewritesCursor = "rawRewrites"

    /// Every statement that deletes raw rows, or changes their device id, calls this in the same transaction.
    static func noteRawRewrite(_ db: Database) throws {
        try db.execute(sql: """
            INSERT INTO cursors (name, value) VALUES (?, 1)
            ON CONFLICT(name) DO UPDATE SET value = cursors.value + 1
            """, arguments: [rawRewritesCursor])
    }

    private static func rawRewrites(_ db: Database) throws -> Int {
        try Int.fetchOne(db, sql: "SELECT value FROM cursors WHERE name = ?", arguments: [rawRewritesCursor]) ?? 0
    }

    /// Where the raw tables stand now, read in one snapshot. Take it BEFORE reading what it is meant to vouch for:
    /// rows that land during the reads are then newer than the mark, and the next comparison reports them.
    public func rawStoreMark() async throws -> RawStoreMark {
        try syncRead { db in
            var frontiers: [RawStoreMark.Table: Int] = [:]
            for table in RawStoreMark.Table.allCases {
                frontiers[table] = try Int.fetchOne(db, sql: "SELECT MAX(rowid) FROM \(table.rawValue)") ?? 0
            }
            // One index seek per device. The table's own MAX(ts) has no index to use and walks every sample.
            let newestHr = try String.fetchAll(db, sql: Self.hrDeviceIdsSQL).compactMap { id in
                try Int.fetchOne(db, sql: "SELECT MAX(ts) FROM hrSample WHERE deviceId = ?", arguments: [id])
            }
            let registry = try String.fetchAll(db, sql: """
                SELECT QUOTE(id) || ':' || QUOTE(brand) || ':' || QUOTE(model) || ':' || QUOTE(status)
                FROM pairedDevice ORDER BY id
                """)
            return RawStoreMark(
                instance: revisionInstanceToken,
                rewrites: try Self.rawRewrites(db),
                frontiers: frontiers,
                hrCount: try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM hrSample") ?? 0,
                hrMaxTs: newestHr.max() ?? 0,
                beats: try Self.beatsByLabel(db),
                registry: registry.joined(separator: ";"),
                devices: try DeviceRegistryStore.all(db))
        }
    }

    /// Labelled and flagged beats are counted by index range. The plain rest is what the table's total leaves:
    /// counting it would walk every beat of a store that has no labels, on every pass (see `v45-rr-source-index`).
    private static func beatsByLabel(_ db: Database) throws -> [RawStoreMark.BeatLabel: Int] {
        let labelled = try Row.fetchAll(db, sql: """
            SELECT srcChannel, tsSuspect, COUNT(*) AS n FROM rrInterval WHERE srcChannel >= 0
            GROUP BY srcChannel, tsSuspect
            UNION ALL
            SELECT NULL, tsSuspect, COUNT(*) FROM rrInterval WHERE srcChannel IS NULL AND tsSuspect >= 0
            GROUP BY tsSuspect
            """)
        var beats: [RawStoreMark.BeatLabel: Int] = [:]
        for row in labelled { beats[.init(channel: row["srcChannel"], suspect: row["tsSuspect"]), default: 0] += row["n"] }
        let total = try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM rrInterval") ?? 0
        beats[.init(channel: nil, suspect: nil)] = total - beats.values.reduce(0, +)
        return beats.filter { $0.value != 0 }
    }

    /// The time span of every raw row stored between two marks, on any device.
    ///
    /// - `nil`: not a plain append, or not provably one. Rows were deleted, moved or relabelled, the device registry
    ///   changed, or the marks are not both this store's. Any night may read differently: check them all.
    /// - `.some(nil)`: nothing was added.
    /// - `.some(span)`: every night whose window `span` does not touch holds the same rows, with the same labels,
    ///   and is read the same way as at `old`.
    public func appendedSpan(since old: RawStoreMark, to new: RawStoreMark) async throws -> ClosedRange<Int>?? {
        guard old.instance == revisionInstanceToken, new.instance == revisionInstanceToken,
              old.rewrites == new.rewrites, old.matchesRegistry(new.devices)
        else { return nil }
        return try syncRead { (db) throws -> ClosedRange<Int>?? in
            // The marks are older than this read. Rows deleted since `new` can no longer be listed below.
            guard try Self.rawRewrites(db) == new.rewrites else { return nil }
            var span: ClosedRange<Int>?
            for table in RawStoreMark.Table.allCases {
                let from = old.frontiers[table, default: 0], to = new.frontiers[table, default: 0]
                let row = try Row.fetchOne(db, sql: """
                    SELECT COUNT(*) AS n, MIN(ts) AS lo, MAX(ts) AS hi FROM \(table.rawValue)
                    WHERE rowid > ? AND rowid <= ?
                    """, arguments: [from, to])
                // Each insert takes the next rowid, so any other count means rows are gone.
                let added: Int = row?["n"] ?? 0
                guard added == to - from else { return nil }
                if table == .hr, new.hrCount - old.hrCount != added { return nil }
                if let lo: Int = row?["lo"], let hi: Int = row?["hi"] {
                    span = min(span?.lowerBound ?? lo, lo)...max(span?.upperBound ?? hi, hi)
                }
            }
            guard try Self.beatsOnlyAppended(db, since: old, to: new) else { return nil }
            return .some(span)
        }
    }

    /// Whether the beats stored at `old` kept their labels, and the new ones leave the older nights' reading alone.
    private static func beatsOnlyAppended(_ db: Database, since old: RawStoreMark, to new: RawStoreMark) throws -> Bool {
        let from = old.frontiers[.rr, default: 0], to = new.frontiers[.rr, default: 0]
        let added = try Row.fetchAll(db, sql: """
            SELECT deviceId, srcChannel, tsSuspect, COUNT(*) AS n FROM rrInterval
            WHERE rowid > ? AND rowid <= ? GROUP BY deviceId, srcChannel, tsSuspect
            """, arguments: [from, to])
        var expected = old.beats
        for row in added { expected[.init(channel: row["srcChannel"], suspect: row["tsSuspect"]), default: 0] += row["n"] }
        guard expected == new.beats else { return false }
        // A device's first labelled beat changes how ALL its nights are read, not only the night it lands in: 5, 6
        // and 7 through `isWhoop5RRSource`, 8 through the source choice in `rrIntervals`.
        for policy in [[5, 6, 7], [8]] {
            let ids = Set(added.compactMap { row -> String? in
                guard let channel: Int = row["srcChannel"], policy.contains(channel) else { return nil }
                return row["deviceId"]
            })
            for id in ids {
                // Newest first and without the device index, which would walk every older unlabelled beat.
                let earlier = try Int.fetchOne(db, sql: """
                    SELECT 1 FROM rrInterval NOT INDEXED WHERE rowid <= ? AND deviceId = ?
                    AND srcChannel IN (\(policy.map(String.init).joined(separator: ", "))) ORDER BY rowid DESC LIMIT 1
                    """, arguments: [from, id])
                if earlier == nil { return false }
            }
        }
        return true
    }
}
