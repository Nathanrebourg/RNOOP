import XCTest
import StrandAnalytics
import WhoopStore
@testable import Strand

final class WeeklyPlanSummaryTests: XCTestCase {
    private func makeWeek(todayIndex: Int) -> [WeeklyPlanDay] {
        let days = ["2026-12-21", "2026-12-22", "2026-12-23", "2026-12-24", "2026-12-25", "2026-12-26", "2026-12-27"]
        return days.enumerated().map { idx, d in
            WeeklyPlanDay(
                day: d,
                sleepMinutes: idx <= todayIndex ? 480 : nil,
                hasRecordedWorkout: idx == 0 || idx == 2,
                isToday: idx == todayIndex,
                isFuture: idx > todayIndex
            )
        }
    }

    func testPercentNilUntilWorkoutsLoadedWhenWorkoutOrStrengthGoalSet() {
        let rows = makeWeek(todayIndex: 3)
        let goals = WeeklyPlanGoals(sleepMinutes: 480, sleepNights: 4, workoutDays: 3)
        let s = WeeklyPlanSummary.build(
            rows: rows, goals: goals, dailyStepsGoal: 0, stepsDaysGoal: 0, strengthMinutesGoal: 0,
            stepsByDay: [:], importedStrengthByDay: [:], workouts: [], workoutsReady: false
        )
        XCTAssertNil(s.percent)
    }

    func testStrengthUsesRecordedSessionsWhenNoImportAndImportWinsPerDay() {
        let rows = makeWeek(todayIndex: 6)
        let goals = WeeklyPlanGoals(sleepMinutes: 480, sleepNights: 0, workoutDays: 0)
        var cal = Calendar.current
        cal.timeZone = .current
        let noon1 = cal.date(from: DateComponents(year: 2026, month: 12, day: 21, hour: 12))!
        let noon2 = cal.date(from: DateComponents(year: 2026, month: 12, day: 22, hour: 12))!
        let w1 = WorkoutRow(startTs: Int(noon1.timeIntervalSince1970), endTs: Int(noon1.timeIntervalSince1970) + 2700, sport: "Weightlifting")
        let w2 = WorkoutRow(startTs: Int(noon2.timeIntervalSince1970), endTs: Int(noon2.timeIntervalSince1970) + 3600, sport: "Strength")
        let w3 = WorkoutRow(startTs: Int(noon2.timeIntervalSince1970) + 7200, endTs: Int(noon2.timeIntervalSince1970) + 9000, sport: "Running")

        // No import: 45 + 60 = 105 min (Running ignored)
        let noImp = WeeklyPlanSummary.build(
            rows: rows, goals: goals, dailyStepsGoal: 0, stepsDaysGoal: 0, strengthMinutesGoal: 120,
            stepsByDay: [:], importedStrengthByDay: [:], workouts: [w1, w2, w3], workoutsReady: true
        )
        XCTAssertEqual(noImp.strengthMinutes, 105, accuracy: 0.1)
        XCTAssertEqual(noImp.daysLeft, 1, "Sunday has 1 day left")

        // Import on Dec 21 (30 min) wins over w1 (45 min); Dec 22 still uses w2 (60 min) -> 90 min
        let withImp = WeeklyPlanSummary.build(
            rows: rows, goals: goals, dailyStepsGoal: 0, stepsDaysGoal: 0, strengthMinutesGoal: 120,
            stepsByDay: [:], importedStrengthByDay: ["2026-12-21": 30], workouts: [w1, w2, w3], workoutsReady: true
        )
        XCTAssertEqual(withImp.strengthMinutes, 90, accuracy: 0.1)
    }

    func testNoGoalsGivesNilPercent() {
        let rows = makeWeek(todayIndex: 2)
        let goals = WeeklyPlanGoals(sleepMinutes: 480, sleepNights: 0, workoutDays: 0)
        let s = WeeklyPlanSummary.build(
            rows: rows, goals: goals, dailyStepsGoal: 0, stepsDaysGoal: 0, strengthMinutesGoal: 0,
            stepsByDay: [:], importedStrengthByDay: [:], workouts: [], workoutsReady: true
        )
        XCTAssertNil(s.percent)
        XCTAssertEqual(s.daysLeft, 5)
    }
}
