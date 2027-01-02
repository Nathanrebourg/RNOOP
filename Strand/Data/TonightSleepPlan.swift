import Foundation

/// Tonight's sleep need: the user's own base need plus the debt left after their last recorded night. Planning
/// figures from `SleepDebt` and `AnalyticsEngine.Rest`, never a stand-in: without enough nights there is none.
struct TonightSleepNeed: Equatable {
    let baseMinutes: Double
    let debtMinutes: Double
    /// False until last night is recorded: the debt then stops at the night before.
    let includesLastNight: Bool

    /// Each part is rounded first, so the total on the card is always the sum of the two parts beside it.
    var totalMinutes: Double { baseMinutes.rounded() + debtMinutes.rounded() }
}

/// What "Tonight's sleep" may state. A wake time appears only when one was really set, and a bedtime only when
/// both the need and the wake time are known.
struct TonightSleepPlan: Equatable {
    enum Wake: Equatable {
        /// The smart alarm is due that morning. `strapWillBuzz` is false when it is saved but this strap will not
        /// be armed with it.
        case alarm(minutes: Int, strapWillBuzz: Bool)
        /// No alarm that morning: the wake time chosen for the wind-down reminder.
        case chosen(minutes: Int)

        var minutes: Int {
            switch self {
            case .alarm(let minutes, _), .chosen(let minutes): return minutes
            }
        }
    }

    /// The smart alarm's settings, as `AppModel.applySmartAlarm` arms them.
    struct Alarm: Equatable {
        let minutes: Int
        let weekdays: Set<Int>
        let overrides: [Int: Int]
        let strapWillBuzz: Bool
    }

    let need: TonightSleepNeed?
    let wake: Wake?

    /// The minute of the day to be asleep by, wrapped past midnight.
    var bedtimeMinutes: Int? {
        guard let need, let wake else { return nil }
        let total = need.totalMinutes
        guard total > 0, total < 1_440 else { return nil }
        return ((wake.minutes - Int(total)) % 1_440 + 1_440) % 1_440
    }

    /// The morning this evening leads to: the calendar day after the LOGICAL day on screen. Between midnight and
    /// 04:00 that day is still yesterday's date, so this stays on the morning about to come.
    static func comingMorning(after day: String, calendar: Calendar = .current) -> Date? {
        guard let parts = PerformanceContext.parseDayComponents(day),
              let start = calendar.date(from: DateComponents(year: parts.year, month: parts.month, day: parts.day))
        else { return nil }
        return calendar.date(byAdding: .day, value: 1, to: start)
    }

    /// The wake time for `morning`: the alarm if it is due then, else the chosen time, else none.
    static func wake(on morning: Date, alarm: Alarm?, chosen: (_ weekday: Int) -> Int?,
                     now: Date = Date(), calendar: Calendar = .current) -> Wake? {
        // `nextSmartAlarmDate` is what the strap is armed from, so this cannot name another time. Asked from the
        // start of that morning: an alarm still pending TODAY must not hide tomorrow's.
        if let alarm,
           let next = AppModel.nextSmartAlarmDate(minutes: alarm.minutes, weekdays: alarm.weekdays,
                                                  overrides: alarm.overrides,
                                                  from: max(now, morning.addingTimeInterval(-1)), calendar: calendar),
           calendar.isDate(next, inSameDayAs: morning) {
            let time = calendar.dateComponents([.hour, .minute], from: next)
            return .alarm(minutes: (time.hour ?? 0) * 60 + (time.minute ?? 0), strapWillBuzz: alarm.strapWillBuzz)
        }
        return chosen(calendar.component(.weekday, from: morning)).map { .chosen(minutes: $0) }
    }
}
