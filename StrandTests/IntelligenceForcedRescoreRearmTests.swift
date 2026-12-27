import XCTest
import WhoopProtocol
import WhoopStore
@testable import Strand

/// Pins what becomes of a re-score request that arrives while a pass is already running.
///
/// The running pass read its inputs before the request came in, so a real update must not be dropped (#899-A):
/// a night synced behind an idle tick used to stay unscored until the next cycle. The engine keeps the
/// strongest request and runs it ONCE when the pass ends. It must also keep what was asked. A finished sync
/// asks for a pass only if something changed, and running it unconditionally re-scored 21 nights over data the
/// first pass had just read: 12 of the 70 passes in one phone's day, 22 minutes of CPU.
///
/// These run the real engine over an in-memory store and count the passes in its log. Android has no shared
/// lock to queue behind, so there is nothing to mirror there.
@MainActor
final class IntelligenceForcedRescoreRearmTests: XCTestCase {
    private enum Request {
        /// A completed offload: worth a pass only if the raw data moved.
        case sync
        /// An edit, an import, "Recalculate": changes scores without changing raw data.
        case edit
        /// The steady-state backstop, which the running pass already covers.
        case idleTick
    }

    private struct Outcome: Equatable {
        /// Passes that ran to the end, the first one included.
        var completed: Int
        /// Follow-ups that stood down because nothing had changed.
        var skipped: Int
    }

    private func engine(over store: WhoopStore) -> IntelligenceEngine {
        let repo = Repository(deviceId: "my-whoop")
        repo.setStoreForTesting(store)
        return IntelligenceEngine(repo: repo, profile: ProfileStore(), deviceId: "my-whoop")
    }

    /// Runs one pass, sends `requests` while it works, and counts what ran once everything has settled.
    private func outcome(of requests: [Request], newRows: Bool = false, historyRepair: Bool = false,
                         line: UInt = #line) async throws -> Outcome {
        var log: [String] = []
        try await withCleanScoringDefaults {
            let store = try await WhoopStore.inMemory()
            let engine = engine(over: store)
            var sending: Task<Void, Never>?
            var overlapped = true
            engine.diagnosticSink = { text, _ in
                log.append(text)
                // Logged once the pass has read its fingerprint, so rows inserted from here on are new to it.
                guard sending == nil, text.hasPrefix("re-score: trigger=") else { return }
                sending = Task { @MainActor in
                    if newRows {
                        let now = Int(Date().timeIntervalSince1970)
                        _ = try? await store.insert(Streams(hr: [HRSample(ts: now, bpm: 60)]), deviceId: "my-whoop")
                    }
                    for request in requests {
                        overlapped = overlapped && engine.computing
                        switch request {
                        case .sync: await engine.analyzeRecent(maxDays: 2, skipIfUnchanged: true)
                        case .edit: await engine.analyzeRecent(maxDays: 2)
                        case .idleTick: await engine.analyzeRecent(maxDays: 2, force: false)
                        }
                    }
                }
            }
            await engine.analyzeRecent(maxDays: 2, preserveUnscoredHistory: historyRepair)
            await sending?.value
            try await engine.waitUntilIdleForTest()
            engine.diagnosticSink = nil
            XCTAssertTrue(overlapped, "every request must land while the first pass is running", line: line)
        }
        return Outcome(completed: log.filter { $0.hasPrefix("re-score: done") }.count,
                       skipped: log.filter { $0.contains("skipped (nothing changed since last run)") }.count)
    }

    // MARK: - Each request alone

    func testAQueuedSyncWithNothingNewDoesNotReScore() async throws {
        let sync = try await outcome(of: [.sync])
        XCTAssertEqual(sync, Outcome(completed: 1, skipped: 1))
    }

    func testAQueuedSyncThatBroughtRowsReScores() async throws {
        let sync = try await outcome(of: [.sync], newRows: true)
        XCTAssertEqual(sync, Outcome(completed: 2, skipped: 0))
    }

    func testAQueuedEditReScoresEvenWithNoNewRows() async throws {
        let edit = try await outcome(of: [.edit])
        XCTAssertEqual(edit, Outcome(completed: 2, skipped: 0))
    }

    func testAnIdleTickIsNotQueued() async throws {
        let tick = try await outcome(of: [.idleTick], newRows: true)
        XCTAssertEqual(tick, Outcome(completed: 1, skipped: 0))
    }

    func testAPassWithNothingQueuedRunsOnce() async throws {
        let quiet = try await outcome(of: [])
        XCTAssertEqual(quiet, Outcome(completed: 1, skipped: 0))
    }

    // MARK: - Several requests: the strongest wins, and runs once

    func testAnEditWinsOverASyncInEitherOrder() async throws {
        let syncFirst = try await outcome(of: [.sync, .edit])
        XCTAssertEqual(syncFirst, Outcome(completed: 2, skipped: 0))
        let editFirst = try await outcome(of: [.edit, .sync])
        XCTAssertEqual(editFirst, Outcome(completed: 2, skipped: 0), "a later sync must not weaken the edit")
    }

    func testAnIdleTickChangesNothingAboutWhatIsQueued() async throws {
        let sync = try await outcome(of: [.sync, .idleTick])
        XCTAssertEqual(sync, Outcome(completed: 1, skipped: 1))
        let edit = try await outcome(of: [.edit, .idleTick])
        XCTAssertEqual(edit, Outcome(completed: 2, skipped: 0))
    }

    func testRepeatedRequestsRunOnce() async throws {
        let syncs = try await outcome(of: Array(repeating: .sync, count: 5), newRows: true)
        XCTAssertEqual(syncs, Outcome(completed: 2, skipped: 0))
        let edits = try await outcome(of: Array(repeating: .edit, count: 5))
        XCTAssertEqual(edits, Outcome(completed: 2, skipped: 0))
    }

    func testARequestIsKeptAtTheStrengthItAskedFor() {
        XCTAssertEqual(QueuedRescore(force: true, skipIfUnchanged: false), .always)
        XCTAssertEqual(QueuedRescore(force: true, skipIfUnchanged: true), .ifChanged)
        XCTAssertEqual(QueuedRescore(force: false, skipIfUnchanged: false), .none)
        XCTAssertEqual(QueuedRescore(force: false, skipIfUnchanged: true), .none)
        XCTAssertEqual([.always, .none, .ifChanged].sorted(), [QueuedRescore.none, .ifChanged, .always])
    }

    // MARK: - Follow-ups that always run

    /// The repair scored years of nights. Whatever was waiting owes the normal recent pass (#2606), and a sync
    /// that brought nothing would otherwise leave By-Day on the full history.
    func testAHistoryRepairIsAlwaysFollowedByTheRecentPass() async throws {
        let sync = try await outcome(of: [.sync], historyRepair: true)
        XCTAssertEqual(sync, Outcome(completed: 2, skipped: 0))
        let quiet = try await outcome(of: [], historyRepair: true)
        XCTAssertEqual(quiet, Outcome(completed: 1, skipped: 0), "nothing waiting, nothing to follow up")
    }

    /// Deleting a duplicate night changes no raw row, so only an unconditional pass re-scores the days that read
    /// it. That pass finds nothing left to heal, and the chain stops there.
    func testADuplicateNightHealReScoresOnceWithNoNewRows() async throws {
        var log: [String] = []
        try await withCleanScoringDefaults {
            let store = try await WhoopStore.inMemory()
            let end = Int(Calendar.current.startOfDay(for: Date()).timeIntervalSince1970) - 12 * 3_600
            let copies = [0, 60].map {
                CachedSleepSession(startTs: end - 8 * 3_600 + $0, endTs: end + $0, efficiency: 0.9,
                                   restingHr: 50, avgHrv: nil, stagesJSON: "[]")
            }
            _ = try await store.upsertSleepSessions(copies, deviceId: "my-whoop-noop")
            let engine = engine(over: store)
            engine.diagnosticSink = { text, _ in log.append(text) }
            await engine.analyzeRecent(maxDays: 2)
            try await engine.waitUntilIdleForTest()
            engine.diagnosticSink = nil
            let left = try await store.sleepSessions(deviceId: "my-whoop-noop", from: 0, to: end + 86_400, limit: 10)
            XCTAssertEqual(left.count, 1, "the heal must have removed one copy")
        }
        XCTAssertEqual(log.filter { $0.hasPrefix("re-score: done") }.count, 2)
    }

    // MARK: - The cost line

    /// Checking that cached days are still current costs seconds on a large store, before anything is scored.
    /// Each completed pass says how much, by stage; a pass that stood down spent none of it.
    func testEachCompletedPassLogsItsValidationTime() async throws {
        var log: [String] = []
        try await withCleanScoringDefaults {
            let engine = engine(over: try await WhoopStore.inMemory())
            engine.diagnosticSink = { text, _ in log.append(text) }
            await engine.analyzeRecent(maxDays: 2)
            await engine.analyzeRecent(maxDays: 2, skipIfUnchanged: true)
            engine.diagnosticSink = nil
        }
        let lines = log.filter { $0.hasPrefix("analyzeRecent validation ") }
        XCTAssertEqual(lines.count, 1, "\(log)")
        XCTAssertNotNil(lines.first?.range(of: #"^analyzeRecent validation total=\d+ms store=\d+ms nights=\d+ms motion=\d+ms$"#,
                                           options: .regularExpression), "\(lines)")
    }
}
