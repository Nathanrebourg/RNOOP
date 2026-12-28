import Foundation
import WhoopStore

/// The cached days the last scoring pass proved current, and where the raw tables stood when it began.
///
/// To prove one night the engine resolves its owner and counts ten raw streams over 54 hours, and a pass repeated
/// that for twenty nights and sixty motion days though a sync adds rows to one or two of them. The store can tell
/// which seconds the new rows cover, so a proven day they do not reach is still current and is not read at all.
///
/// Rebuilt by every pass from what THAT pass proved. A day whose reads failed, or whose cached result a pass could
/// not confirm, is simply missing, and the next pass reads it.
struct ProvenDays {
    /// What a day's result rests on besides its raw rows. The device registry is part of `mark`, and a change of
    /// settings empties the cache itself.
    struct Day: Equatable, Sendable {
        /// The seconds the result was read from.
        let window: ClosedRange<Int>
        /// The device the day is assigned to, when it is. That outranks every other rule.
        let assignedOwner: String?
        /// The switches that are part of a night's key and hold for the whole pass. A motion day has none.
        var switches = ""
    }

    /// Taken before the pass read anything, so rows that landed during the pass count as new to the next one.
    let mark: RawStoreMark
    /// When a pass last read every day rather than trust an earlier proof.
    var fullCheckAt: Date
    var nights: [String: Day]
    /// Filled in once the motion days have had their turn. A pass that stops before them leaves none proven.
    var motion: [String: Day] = [:]
}

/// Which cached days a pass has to read again. Today is always read; this is about the past ones.
enum CachedDayCheck: Equatable, Sendable {
    /// All of them.
    case all(Reason)
    /// Those the raw rows added since the last pass reach. nil when none were added.
    case reached(by: ClosedRange<Int>?)

    enum Reason: String, Sendable {
        /// No earlier pass in this process to build on.
        case launch
        /// The wearer or an edit asked for the pass, so it takes nothing for granted.
        case asked
        /// It has been `fullCheckInterval` since the last time.
        case sixHours = "6h"
        /// Something other than an append happened to the raw rows, or the device registry changed.
        case rewrite
        /// The device registry changed after the pass took its mark, before it listed the devices.
        case changed
        /// The raw tables could not be read.
        case unreadable
    }

    /// Past days left alone, and past days read.
    struct Count: Equatable, Sendable {
        var fast = 0
        var full = 0
    }

    /// The most a wrong proof could cost is this long on an old score. None is known; it is a limit, not a fix.
    static let fullCheckInterval: TimeInterval = 6 * 3_600

    /// Whether a day is current without reading it: `proof` describes it as it still is, and no new raw row falls in
    /// its window.
    func leavesAlone(_ day: ProvenDays.Day, provenAs proof: ProvenDays.Day?) -> Bool {
        guard case .reached(let span) = self, proof == day else { return false }
        return span.map { !$0.overlaps(day.window) } ?? true
    }

    /// One line per pass: what the proofs saved, and what made it read the rest.
    func logLine(nights: Count, motion: Count, offsetSec: Int) -> String {
        let why: String
        switch self {
        case .all(let reason):
            why = "fullCheck=\(reason.rawValue)"
        case .reached(by: nil):
            why = "newRows=none"
        case .reached(by: .some(let span)):
            why = "newRows=\(IntelligenceEngine.diagClock(span.lowerBound, offsetSec: offsetSec))"
                + "..\(IntelligenceEngine.diagClock(span.upperBound, offsetSec: offsetSec))"
        }
        return "analyzeRecent spanReuse nights fast=\(nights.fast) full=\(nights.full) "
            + "motion fast=\(motion.fast) full=\(motion.full) \(why)"
    }
}
