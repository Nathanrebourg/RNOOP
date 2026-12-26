import XCTest
@testable import Strand

/// "Tonight's sleep" may only state a wake time someone really set, for the morning this evening leads to, and a
/// bedtime only when both the need and the wake time are known.
@MainActor
final class TonightSleepPlanTests: XCTestCase {
    private let calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Europe/Paris")!
        return calendar
    }()
    private func at(_ day: Int, _ hour: Int, _ minute: Int = 0) -> Date {
        calendar.date(from: DateComponents(year: 2026, month: 12, day: day, hour: hour, minute: minute))!
    }
    private func need(_ base: Double = 480, debt: Double = 0) -> TonightSleepNeed {
        TonightSleepNeed(baseMinutes: base, debtMinutes: debt, includesLastNight: true)
    }
    private func alarm(_ minutes: Int, on weekdays: Set<Int> = [], overrides: [Int: Int] = [:],
                       strapWillBuzz: Bool = true) -> TonightSleepPlan.Alarm {
        .init(minutes: minutes, weekdays: weekdays, overrides: overrides, strapWillBuzz: strapWillBuzz)
    }
    /// 26 December 2026 is a Saturday (7), so the coming morning is a Sunday (1).
    private func wake(_ alarm: TonightSleepPlan.Alarm?, chosen: [Int: Int] = [:], now: Date) -> TonightSleepPlan.Wake? {
        TonightSleepPlan.wake(on: TonightSleepPlan.comingMorning(after: "2026-12-26", calendar: calendar)!,
                              alarm: alarm, chosen: { chosen[$0] }, now: now, calendar: calendar)
    }

    // MARK: - bedtime

    func testBedtimeIsTheWakeTimeMinusTheNeedAcrossMidnight() {
        // Base 8 h, 99 min of debt, up at 07:00: asleep by 21:21.
        XCTAssertEqual(TonightSleepPlan(need: need(debt: 99), wake: .chosen(minutes: 420)).bedtimeMinutes, 21 * 60 + 21)
        XCTAssertEqual(TonightSleepPlan(need: need(), wake: .chosen(minutes: 540)).bedtimeMinutes, 60)
    }

    func testNothingStandsInForAMissingWakeTimeOrNeed() {
        XCTAssertNil(TonightSleepPlan(need: need(), wake: nil).bedtimeMinutes)
        XCTAssertNil(TonightSleepPlan(need: nil, wake: .chosen(minutes: 420)).bedtimeMinutes)
        XCTAssertNil(TonightSleepPlan(need: need(0), wake: .chosen(minutes: 420)).bedtimeMinutes)
        XCTAssertNil(TonightSleepPlan(need: need(2_000), wake: .chosen(minutes: 420)).bedtimeMinutes)
        XCTAssertNil(wake(nil, now: at(26, 22)), "nobody set a wake time, so there is none")
    }

    // MARK: - wake time

    func testAnAlarmDueOnTheComingMorningIsTheWakeTime() {
        XCTAssertEqual(wake(alarm(420), chosen: [1: 500], now: at(26, 22)), .alarm(minutes: 420, strapWillBuzz: true))
        XCTAssertEqual(wake(alarm(420, strapWillBuzz: false), now: at(26, 22)), .alarm(minutes: 420, strapWillBuzz: false))
        // The day's own time, as the strap would be armed with it.
        XCTAssertEqual(wake(alarm(420, overrides: [1: 555, 2: 300]), now: at(26, 22)),
                       .alarm(minutes: 555, strapWillBuzz: true))
    }

    func testAnAlarmForOtherDaysLeavesTheChosenTime() {
        let weekdaysOnly = alarm(420, on: [2, 3, 4, 5, 6])
        XCTAssertEqual(wake(weekdaysOnly, chosen: [1: 540], now: at(26, 22)), .chosen(minutes: 540))
        XCTAssertNil(wake(weekdaysOnly, now: at(26, 22)))
    }

    /// After midnight the day on screen is still the 26th (it turns at 04:00), and the morning people are about to
    /// sleep towards is the 27th, not the 28th.
    func testAfterMidnightTheComingMorningIsStillTheSameOne() {
        XCTAssertEqual(TonightSleepPlan.comingMorning(after: "2026-12-26", calendar: calendar), at(27, 0))
        XCTAssertEqual(wake(alarm(420, overrides: [2: 300]), now: at(27, 0, 30)), .alarm(minutes: 420, strapWillBuzz: true))
        // Already rung: it can no longer wake anybody that morning.
        XCTAssertEqual(wake(alarm(180), chosen: [1: 540], now: at(27, 3, 30)), .chosen(minutes: 540))
    }

    /// The day after the clocks change is 23 or 25 hours away, but it is still the next calendar day.
    func testTheComingMorningSurvivesAClockChange() {
        XCTAssertEqual(TonightSleepPlan.comingMorning(after: "2026-10-24", calendar: calendar),
                       calendar.date(from: DateComponents(year: 2026, month: 10, day: 25)))
        XCTAssertNil(TonightSleepPlan.comingMorning(after: "not a day", calendar: calendar))
    }

    // MARK: - the stored wake time

    func testAWakeTimeCountsOnlyOnceItWasChosen() {
        let defaults = UserDefaults.standard
        let keys = [WindDownNudge.wakeKey, WindDownNudge.perDayWakeKey]
        let saved = keys.map { defaults.object(forKey: $0) }
        defer { for (key, value) in zip(keys, saved) { defaults.set(value, forKey: key) } }
        keys.forEach(defaults.removeObject)

        XCTAssertNil(WindDownNudge.chosenWakeMinutes(forWeekday: 1))
        XCTAssertEqual(WindDownNudge.wakeMinutes, 420, "the reminder keeps its own default")
        WindDownNudge.setWakeMinutes(450)
        XCTAssertEqual(WindDownNudge.chosenWakeMinutes(forWeekday: 1), 450)
        WindDownNudge.setWakeOverride(weekday: 1, minutes: 555)
        XCTAssertEqual(WindDownNudge.chosenWakeMinutes(forWeekday: 1), 555)
        XCTAssertEqual(WindDownNudge.chosenWakeMinutes(forWeekday: 2), 450)
    }
}
