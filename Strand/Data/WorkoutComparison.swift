import Foundation
import WhoopStore

/// What one session is compared with: the user's own sessions of the same sport over the 30 days before it. An average
/// stands on at least three sessions that recorded the value; below that there is nothing to compare with.
struct WorkoutComparison: Equatable {
    static let days = 30
    static let minimumSessions = 3
    /// Names nobody chose for a sport. Two of them can be a walk and a ride, so there is no "this sport" to average.
    private static let unnamed: Set<String> = ["activity", "workout", "other"]

    /// Earlier sessions of this sport, whichever values they recorded.
    let sessions: Int
    /// On the stored 0–100 axis, like the session's own.
    let strain: Double?
    let steps: Double?
    let energyKcal: Double?
    let avgHr: Double?
    let maxHr: Double?
    let durationS: Double?
    let distanceM: Double?

    static func build(for row: WorkoutRow, among rows: [WorkoutRow]) -> WorkoutComparison? {
        let sport = WorkoutSource.sportKey(row.sport)
        guard !unnamed.contains(sport) else { return nil }
        // Only sessions that were over when this one began: that leaves out the session itself, and its copy from
        // another source that started a few seconds earlier.
        let earlier = rows.filter {
            $0.startTs >= row.startTs - days * 86_400 && $0.startTs < row.startTs && $0.endTs <= row.startTs
                && WorkoutSource.sportKey($0.sport) == sport
        }
        func average(_ value: (WorkoutRow) -> Double?) -> Double? {
            let recorded = earlier.compactMap(value).filter(\.isFinite)
            return recorded.count >= minimumSessions ? recorded.reduce(0, +) / Double(recorded.count) : nil
        }
        /// Zero means "not recorded" for everything but the effort, which an easy session can leave at zero.
        func positive(_ value: Double?) -> Double? { value.flatMap { $0 > 0 ? $0 : nil } }

        let found = WorkoutComparison(
            sessions: earlier.count,
            strain: average { $0.strain.flatMap { $0 >= 0 ? $0 : nil } },
            steps: average { positive($0.steps.map(Double.init)) },
            energyKcal: average { positive($0.energyKcal) },
            avgHr: average { positive($0.avgHr.map(Double.init)) },
            maxHr: average { positive($0.maxHr.map(Double.init)) },
            durationS: average { positive($0.durationS ?? Double($0.endTs - $0.startTs)) },
            distanceM: average { positive($0.distanceM) })
        return found.hasAnyAverage ? found : nil
    }

    private var hasAnyAverage: Bool {
        [strain, steps, energyKcal, avgHr, maxHr, durationS, distanceM].contains { $0 != nil }
    }
}

/// One heart-rate zone's part of a session.
struct WorkoutZoneShare: Equatable, Identifiable {
    let zone: Int
    let minutes: Double
    /// 0…1.
    let fraction: Double
    var id: Int { zone }

    /// Zones 5 to 1, then zone 0 (under zone 1) when its time is known. Shares are of everything counted, or of `total`
    /// minutes: a WHOOP export leaves zone 0 out, and its percentages are of the whole session.
    static func rows(minutes: [Double], belowMinutes: Double?, of total: Double? = nil) -> [WorkoutZoneShare] {
        guard minutes.count == 5 else { return [] }
        let counted = minutes.reduce(0, +) + (belowMinutes ?? 0)
        let whole = total ?? counted
        guard counted > 0, whole > 0, counted.isFinite, whole.isFinite else { return [] }
        func share(_ zone: Int, _ minutes: Double) -> WorkoutZoneShare {
            WorkoutZoneShare(zone: zone, minutes: minutes, fraction: minutes / whole)
        }
        return (1...5).reversed().map { share($0, minutes[$0 - 1]) } + (belowMinutes.map { [share(0, $0)] } ?? [])
    }
}
