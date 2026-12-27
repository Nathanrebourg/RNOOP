import Foundation

/// Named-holder set for BLE realtime heart-rate streaming so duplicate acquires from the same surface
/// never leak a ref-count and an active workout keeps streaming even if LiveWorkoutView is swiped away.
struct RealtimeHolds: Equatable, Sendable {
    enum Holder: String, Hashable, Sendable {
        case liveView
        case liveWorkoutView
        case activeWorkout
        case preWorkout
        case breathing
        case liveSessionRunner
        case menuBar
    }

    private(set) var holders: Set<Holder> = []

    var isActive: Bool { !holders.isEmpty }

    /// Returns true ONLY when the stream transitions from inactive (0 holders) to active (1 holder).
    @discardableResult
    mutating func acquire(_ holder: Holder) -> Bool {
        let wasActive = isActive
        guard holders.insert(holder).inserted else { return false }
        return !wasActive
    }

    /// Returns true ONLY when the stream transitions from active (1 holder) to inactive (0 holders).
    @discardableResult
    mutating func release(_ holder: Holder) -> Bool {
        let wasActive = isActive
        guard holders.remove(holder) != nil else { return false }
        return wasActive && !isActive
    }
}
