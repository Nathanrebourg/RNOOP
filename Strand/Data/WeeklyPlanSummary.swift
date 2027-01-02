import Foundation
import StrandAnalytics
import WhoopStore

/// Unified "My Plan" calculation shared by Home (`PerformanceExperienceView`) and `WeeklyPlanView`.
/// Uses only recorded data: imported `strength_min` wins per day when present, otherwise recorded
/// strength workouts supply the minutes. Overall % stays nil until workouts are loaded whenever a
/// workout or strength goal is active, so the percentage never jumps mid-load.
struct WeeklyPlanSummary: Equatable, Sendable {
    let sleepNights: Int
    let sleepObservedNights: Int
    let workoutDays: Int
    let stepDays: Int
    let strengthMinutes: Double
    let percent: Int?
    let daysLeft: Int

    static func isStrengthSport(_ sport: String) -> Bool {
        let lowered = sport.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !lowered.isEmpty else { return false }
        let keywords = [
            "strength",
            "weightlifting",
            "functional fitness",
            "crossfit",
            "bodybuilding",
            "powerlifting",
            "resistance training",
            "kettlebell",
            "calisthenics",
            "barbell",
            "musculation",
            "haltérophilie"
        ]
        return keywords.contains { lowered.contains($0) }
    }

    /// Recorded strength minutes per local day. Shared with the Effort page, so both state one figure.
    static func strengthMinutesByDay(_ workouts: [WorkoutRow]) -> [String: Double] {
        workouts.reduce(into: [:]) { total, workout in
            guard isStrengthSport(workout.sport), workout.endTs > workout.startTs else { return }
            let day = Repository.localDayKey(Date(timeIntervalSince1970: TimeInterval(workout.startTs)))
            total[day, default: 0] += Double(workout.endTs - workout.startTs) / 60
        }
    }

    static func build(
        rows: [WeeklyPlanDay],
        goals: WeeklyPlanGoals,
        dailyStepsGoal: Int,
        stepsDaysGoal: Int,
        strengthMinutesGoal: Int,
        stepsByDay: [String: Double],
        importedStrengthByDay: [String: Double],
        workouts: [WorkoutRow],
        workoutsReady: Bool
    ) -> WeeklyPlanSummary {
        let progress = WeeklyPlanEngine.progress(rows: rows, goals: goals)
        let observed = rows.filter { !$0.isFuture }
        let daysLeft = rows.filter { $0.isFuture || $0.isToday }.count

        let stepDays: Int
        if dailyStepsGoal > 0 {
            stepDays = observed.filter { row in
                guard let v = stepsByDay[row.day], v.isFinite else { return false }
                return v >= Double(dailyStepsGoal)
            }.count
        } else {
            stepDays = 0
        }

        let workoutStrengthByDay = workoutsReady ? strengthMinutesByDay(workouts) : [:]

        var totalStrength = 0.0
        for row in observed {
            if let imp = importedStrengthByDay[row.day], imp.isFinite, imp > 0 {
                totalStrength += imp
            } else if workoutsReady, let mins = workoutStrengthByDay[row.day] {
                totalStrength += mins
            }
        }

        let needsWorkouts = goals.workoutDays > 0 || strengthMinutesGoal > 0
        let percent: Int?
        if needsWorkouts && !workoutsReady {
            percent = nil
        } else {
            var fractions: [Double] = []
            if goals.sleepNights > 0 {
                fractions.append(min(1, Double(progress.sleepNights) / Double(goals.sleepNights)))
            }
            if goals.workoutDays > 0 {
                fractions.append(min(1, Double(progress.workoutDays) / Double(goals.workoutDays)))
            }
            if dailyStepsGoal > 0 && stepsDaysGoal > 0 {
                fractions.append(min(1, Double(stepDays) / Double(stepsDaysGoal)))
            }
            if strengthMinutesGoal > 0 {
                fractions.append(min(1, totalStrength / Double(strengthMinutesGoal)))
            }
            percent = fractions.isEmpty
                ? nil
                : Int((fractions.reduce(0, +) / Double(fractions.count) * 100).rounded())
        }

        return WeeklyPlanSummary(
            sleepNights: progress.sleepNights,
            sleepObservedNights: progress.sleepObservedNights,
            workoutDays: progress.workoutDays,
            stepDays: stepDays,
            strengthMinutes: totalStrength,
            percent: percent,
            daysLeft: daysLeft
        )
    }

    static func formattedDay(_ dayKey: String, locale: Locale = AppClock.activeLocale) -> String {
        guard let date = parseDayKey(dayKey) else { return dayKey }
        let df = DateFormatter()
        df.locale = locale
        df.setLocalizedDateFormatFromTemplate("EEEdMMM")
        return df.string(from: date)
    }

    static func formattedRange(first: String, last: String, locale: Locale = AppClock.activeLocale) -> String {
        "\(formattedDay(first, locale: locale)) – \(formattedDay(last, locale: locale))"
    }

    private static func parseDayKey(_ dayKey: String) -> Date? {
        let df = DateFormatter()
        df.locale = Locale(identifier: "en_US_POSIX")
        df.dateFormat = "yyyy-MM-dd"
        return df.date(from: dayKey)
    }
}
