import Foundation

/// Which day a dated page shows once the logical day has turned (04:00) while the app stayed alive. The strap keeps
/// the process running all night, so a day fixed when the page was built is yesterday by the morning.
enum DayRollover {
    /// A root page (Home, Health) always opens on the new day. A pushed page follows only if it was showing what was
    /// then today: someone reading an older day keeps it.
    static func day(showing day: String, previousToday: String, today: String, isRoot: Bool) -> String {
        guard today != previousToday else { return day }
        return isRoot || day == previousToday ? today : day
    }

    /// One day per sideways swipe, never past today nor before the first recorded day.
    static func swiped(from day: String, by offset: Int, today: String, earliest: String?) -> String {
        guard let context = PerformanceContext(day: day, domain: .today) else { return day }
        let next = min(today, context.shiftedDay(by: offset))
        return next < (earliest ?? next) ? day : next
    }
}
