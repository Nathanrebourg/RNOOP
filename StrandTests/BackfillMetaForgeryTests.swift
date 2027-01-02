import XCTest
@testable import Strand
import WhoopProtocol
import WhoopStore

/// Scenario "Zustandstreibende Tore fordern das volle Urteil / Verlaufs-Metadaten können nicht
/// gefälscht werden", end to end through the offload state machine (E3): parser → history-metadata
/// classifier → trim acknowledgement.
///
/// This is the P0 path of the whole change. A HISTORY_END the app acts on advances the trim cursor and
/// acknowledges the strap, which frees the records it just sent. A frame that only LOOKS like one —
/// a wrong header checksum, a declared length under the family minimum, a cut-off CRC32 trailer —
/// must therefore reach neither the acknowledgement nor the chunk boundary.
///
/// Each frame is a protocol-correct HISTORY_END — built here, at the 25-byte size a real one has —
/// broken in exactly ONE way, and every test asserts up front that the frame still decodes as a
/// HISTORY_END. Without that precondition a passing test would only prove that unreadable bytes are
/// unreadable.
final class BackfillMetaForgeryTests: XCTestCase {

    private final class NoopStore: BackfillStoreWriting {
        @discardableResult
        func insert(_ streams: Streams, deviceId: String) async throws
            -> (hr: Int, rr: Int, events: Int, battery: Int,
                spo2: Int, skinTemp: Int, resp: Int, gravity: Int) {
            (streams.hr.count, streams.rr.count, 0, 0,
             streams.spo2.count, streams.skinTemp.count, streams.resp.count, streams.gravity.count)
        }
        func enqueueRawBatch(_ meta: RawBatchMeta, frames: [[UInt8]]) async throws {}
        func setCursor(_ name: String, _ value: Int) async throws {}
        func cursor(_ name: String) async throws -> Int? { nil }
    }

    private func le32(_ v: UInt32) -> [UInt8] {
        [UInt8(v & 0xFF), UInt8((v >> 8) & 0xFF), UInt8((v >> 16) & 0xFF), UInt8((v >> 24) & 0xFF)]
    }

    /// A protocol-correct WHOOP 4.0 HISTORY_END (METADATA, meta_type 2) carrying unix + trim cursor.
    private func historyEndFrame(unix: UInt32 = 1_700_000_000, trim: UInt32 = 70_476) -> [UInt8] {
        frameFromPayload(le32(unix) + [0, 0] + le32(0) + le32(trim), type: 49, seq: 0, cmd: 2)
    }

    /// Collects every trim acknowledgement the Backfiller issues. `@MainActor` because `Backfiller` is.
    @MainActor private func makeBackfiller(_ acks: @escaping (UInt32) -> Void) -> Backfiller {
        Backfiller(store: NoopStore(), deviceId: "test", ackTrim: { trim, _ in acks(trim) })
    }

    // MARK: - control: the intact frame does acknowledge

    @MainActor func testAnIntactHistoryEndAcknowledgesTheTrim() async {
        var acked: [UInt32] = []
        let backfiller = makeBackfiller { acked.append($0) }
        backfiller.begin(family: .whoop4)
        await backfiller.ingest(historyEndFrame())
        XCTAssertEqual(acked, [70_476], "control: a real HISTORY_END must still advance the offload")
    }

    // MARK: - a forged or damaged HISTORY_END acknowledges nothing

    @MainActor func testAHistoryEndWithABrokenHeaderChecksumAcknowledgesNothing() async {
        var frame = historyEndFrame()
        frame[3] ^= 0xFF                                   // CRC-8 over the length field only
        let parsed = parseFrame(frame, family: .whoop4)
        XCTAssertEqual(parsed.crcOK, true, "precondition: the payload CRC32 still verifies")
        XCTAssertEqual(parsed.parsed["meta_type"], .string("HISTORY_END(2)"),
                       "precondition: it still decodes as a history end")
        XCTAssertEqual(parsed.parsed["trim_cursor"]?.intValue, 70_476,
                       "precondition: the trim cursor it carries is readable")

        var acked: [UInt32] = []
        let backfiller = makeBackfiller { acked.append($0) }
        backfiller.begin(family: .whoop4)
        await backfiller.ingest(frame)
        XCTAssertTrue(acked.isEmpty,
                      "acking on this frame frees records the strap would then delete, got \(acked)")
    }

    @MainActor func testAHistoryEndWithADeclaredLengthBelowTheMinimumAcknowledgesNothing() async {
        var frame = historyEndFrame()
        frame[1] = 6; frame[2] = 0                         // declared 6 → total 10, under the 11-byte floor
        frame[3] = crc8(frame, 1, 3)                       // with a CORRECT checksum for that word
        XCTAssertEqual(parseFrame(frame, family: .whoop4).rejectReason, .belowMinimumLength)

        var acked: [UInt32] = []
        let backfiller = makeBackfiller { acked.append($0) }
        backfiller.begin(family: .whoop4)
        await backfiller.ingest(frame)
        XCTAssertTrue(acked.isEmpty, "got \(acked)")
    }

    @MainActor func testAHistoryEndWithATruncatedTrailerAcknowledgesNothing() async {
        let frame = Array(historyEndFrame().dropLast(2))
        let parsed = parseFrame(frame, family: .whoop4)
        XCTAssertEqual(parsed.rejectReason, .lengthMismatch)
        XCTAssertEqual(parsed.parsed["meta_type"], .string("HISTORY_END(2)"),
                       "precondition: without the gate this frame WOULD read as a history end")

        var acked: [UInt32] = []
        let backfiller = makeBackfiller { acked.append($0) }
        backfiller.begin(family: .whoop4)
        await backfiller.ingest(frame)
        XCTAssertTrue(acked.isEmpty, "got \(acked)")
    }

    @MainActor func testAHistoryEndWithTrailingBytesAcknowledgesNothing() async {
        let frame = historyEndFrame() + [0x00, 0x00]
        XCTAssertEqual(parseFrame(frame, family: .whoop4).rejectReason, .lengthMismatch)

        var acked: [UInt32] = []
        let backfiller = makeBackfiller { acked.append($0) }
        backfiller.begin(family: .whoop4)
        await backfiller.ingest(frame)
        XCTAssertTrue(acked.isEmpty, "got \(acked)")
    }

    /// The other half of the forgery: HISTORY_COMPLETE ends the whole offload. A damaged one must not
    /// close a session that is still mid-flight.
    @MainActor func testADamagedHistoryCompleteDoesNotEndTheOffload() async {
        var complete = frameFromPayload([], type: 49, seq: 0, cmd: 3)
        complete[3] ^= 0xFF
        XCTAssertEqual(parseFrame(complete, family: .whoop4).parsed["meta_type"],
                       .string("HISTORY_COMPLETE(3)"), "precondition: it still decodes as complete")

        let backfiller = makeBackfiller { _ in }
        backfiller.begin(family: .whoop4)
        XCTAssertTrue(backfiller.isBackfilling, "precondition: the session is open")
        await backfiller.ingest(complete)
        XCTAssertTrue(backfiller.isBackfilling, "a damaged HISTORY_COMPLETE must not close the session")

        // Control: the same frame INTACT does close it, so the gate is what made the difference.
        let control = makeBackfiller { _ in }
        control.begin(family: .whoop4)
        await control.ingest(frameFromPayload([], type: 49, seq: 0, cmd: 3))
        XCTAssertFalse(control.isBackfilling)
    }

    // MARK: - chunk boundaries and acknowledgement order

    /// The records each chunk decoded, by their own unix timestamp. The extractor runs OFF the main actor,
    /// so the log is lock-protected.
    private final class ChunkLog: @unchecked Sendable {
        private let lock = NSLock()
        private var chunks: [[Int]] = []
        func append(_ records: [Int]) { lock.lock(); chunks.append(records); lock.unlock() }
        var all: [[Int]] { lock.lock(); defer { lock.unlock() }; return chunks }
    }

    private func hexBytes(_ s: String) -> [UInt8] {
        stride(from: 0, to: s.count, by: 2).map { offset in
            let start = s.index(s.startIndex, offsetBy: offset)
            return UInt8(s[start..<s.index(start, offsetBy: 2)], radix: 16)!
        }
    }

    @MainActor private func makeRecordingBackfiller(_ chunks: ChunkLog,
                                                    acks: @escaping (UInt32) -> Void) -> Backfiller {
        Backfiller(store: NoopStore(), deviceId: "test", ackTrim: { trim, _ in acks(trim) },
                   extract: { parsed, _, _, _, _, _ in
                       chunks.append(parsed.compactMap { $0.parsed["unix"]?.intValue })
                       return Streams()
                   })
    }

    /// `ingest` parses only the metadata frames that steer the offload and buffers everything else as it
    /// is. This pins what that must never change: every record is decoded with the chunk that was open when
    /// it arrived, in arrival order, and the strap is acknowledged once per HISTORY_END, in order. A record
    /// in the wrong chunk would be acknowledged before it is stored, and the strap would then delete it.
    @MainActor func testRecordsKeepTheirChunkAndTheirOrderAndEachEndIsAcknowledgedOnce() async {
        // Three real WHOOP 4.0 v25 records, one second apart (BackfillerSessionTallyTests).
        let records = [
            "aa50000c2f190013390000140d2b6a4075010068a2010032fdbcfd98fdd3fdccfd47ffb00366064f073e06c103d3016cffa2fc87fa2ffae5fdbe03140675060c0510012dff1bfec0018f3c500500010068dc8f44",
            "aa50000c2f190014390000150d2b6a487001003ab301008dfd6afdaffda9fdaffd68fddbfb0dfc09fd77fe89fe62febffec9fe91ff0bff81ff5fff3e00d600790078ff3dff4bff801d553c5005010000d7c016b3",
            "aa50000c2f190015390000160d2b6a586b01006d8f0100a3ff94ffc4ffbcffbeff22004a009400cb0048005d006b004400d700130115013301f20088001d0031ffd9fe5eff75ff0048933c50050001008bdf2c2c",
        ].map(hexBytes)
        let first = 1_781_206_292
        let chunks = ChunkLog()
        var acked: [UInt32] = []
        let backfiller = makeRecordingBackfiller(chunks) { acked.append($0) }
        backfiller.begin(family: .whoop4)

        await backfiller.ingest(records[0])
        await backfiller.ingest(records[1])
        await backfiller.ingest(historyEndFrame(trim: 1))
        await backfiller.ingest(records[2])
        await backfiller.ingest(historyEndFrame(trim: 2))
        await backfiller.ingest(historyEndFrame(trim: 3))   // an END that carries no records still acks
        XCTAssertTrue(backfiller.isBackfilling)
        await backfiller.ingest(frameFromPayload([], type: 49, seq: 0, cmd: 3))

        XCTAssertEqual(chunks.all, [[first, first + 1], [first + 2]])
        XCTAssertEqual(acked, [1, 2, 3])
        XCTAssertFalse(backfiller.isBackfilling, "HISTORY_COMPLETE closes the session")

        // Closed: a late record is not buffered, so the next END has nothing to decode.
        await backfiller.ingest(records[0])
        await backfiller.ingest(historyEndFrame(trim: 4))
        XCTAssertEqual(chunks.all.count, 2, "a record after HISTORY_COMPLETE must not open a chunk")
    }

    /// The same contract on real WHOOP 5.0 frames, where the type byte sits four bytes later. HISTORY_START
    /// drops what the previous stream left behind, so the chunk holds only the records after it.
    @MainActor func testTheWhoop5MarkersSteerTheSameStateMachine() async {
        let recordA = hexBytes("aa01740001003fb12f1280733d8401b69f266a66460066025a0265020000000000007b0a8d656463ff0012163cf6a439bf2924fd3ed763fe3e3200aa000000000000000000f7000901f10b0007010c020c00000000000000000000000000000000000000000000000100656f1e1e0000009d61a7c00000003e862817")
        let recordB = hexBytes("aa01740001003fb12f1280753d8401b89f266a664600650153020000000000000000f8018d656365ff80702f3c7b7039bf71f5fd3e142a003f3200aa000000000000000000f7000901f30b0007010c020c0000000000000000000000000000000000000000000000010066701f1e0000005e77a8c00000001194fc6a")
        let start = hexBytes("aa012c0001002cd1312c0184a3266ad7230d0000005200000000000000320000002600000001000000000000000b010034497926")
        let end = hexBytes("aa011c00010023d1316a0284a3266a0a373d00000041b601001000000000000044d21e3d")
        let chunks = ChunkLog()
        var acked: [UInt32] = []
        let backfiller = makeRecordingBackfiller(chunks) { acked.append($0) }
        backfiller.begin(family: .whoop5)

        await backfiller.ingest(recordB)
        await backfiller.ingest(start)
        await backfiller.ingest(recordA)
        await backfiller.ingest(recordB)
        await backfiller.ingest(end)

        XCTAssertEqual(chunks.all, [[1_780_916_150, 1_780_916_152]])
        XCTAssertEqual(acked, [112_193])
        XCTAssertTrue(backfiller.isBackfilling, "only HISTORY_COMPLETE closes the session")
    }

    // MARK: - the acknowledgement block is EXEMPT from the payload bound (D7, decision 4)

    /// The eight bytes the trim acknowledgement mirrors back to the strap reach INTO the CRC32 trailer
    /// by design: on the real 25-byte HISTORY_END the trailer starts at 21 and the block runs 17…25.
    /// It is an opaque echo, not a decoded field, so the payload bound that now clamps every named
    /// field must not touch it.
    ///
    /// This is the CALLER-side half of that exemption. The protocol package pins the slice itself; what
    /// is pinned here is that the app's own reader still hands eight bytes to the ack. Clamped to the
    /// trailer it would yield four, and the strap would be acknowledged with a block it never sent —
    /// either it refuses the acknowledgement and the offload stops, or it trims on an altered block.
    /// Both outcomes are the permanent data loss this whole change exists to prevent, arriving through
    /// the fix rather than the bug.
    @MainActor func testTheWhoop4AcknowledgementBlockIsEightBytesAndReachesIntoTheTrailer() {
        let frame = historyEndFrame()
        XCTAssertEqual(frame.count, 25, "precondition: the real HISTORY_END size the exemption is about")
        let declared = Int(frame[1]) | (Int(frame[2]) << 8)
        XCTAssertEqual(declared, 21, "precondition: the CRC32 trailer starts at 21")

        let endData = Backfiller.endData(from: frame, family: .whoop4)
        XCTAssertEqual(endData?.count, 8, "eight bytes, not the four a trailer clamp would leave")
        XCTAssertEqual(endData, Array(frame[17..<25]), "…and exactly the bytes at 17…25, unaltered")
        XCTAssertNotEqual(endData, Array(frame[17..<21]) + [0, 0, 0, 0],
                          "a clamped-then-padded block is not the same echo")
    }

    /// The 5/MG twin of the same slice (frame[21…29]), so a later tidy-up cannot narrow one family
    /// while the other keeps working.
    @MainActor func testTheWhoop5AcknowledgementBlockIsAlsoEightBytes() {
        let frame = puffinCommandFrame(cmd: 2, seq: 0,
                                       payload: [UInt8](repeating: 7, count: 20), type: 49)
        XCTAssertGreaterThanOrEqual(frame.count, 29, "precondition: long enough to hold the block")
        let endData = Backfiller.endData(from: frame, family: .whoop5)
        XCTAssertEqual(endData?.count, 8)
        XCTAssertEqual(endData, Array(frame[21..<29]))
    }

    /// The guard the exemption does keep: a frame too short to hold the block yields nil rather than a
    /// short read. Not-enough-bytes is a different answer from four-bytes-because-we-clamped.
    @MainActor func testAFrameTooShortForTheBlockYieldsNilRatherThanAShortRead() {
        XCTAssertNil(Backfiller.endData(from: frameFromPayload([], type: 49, seq: 0, cmd: 2),
                                        family: .whoop4))
    }
}
