#if os(iOS)
import SwiftUI
import StrandDesign
import StrandAnalytics

/// "Tonight's sleep" on Home: when to be asleep, when to wake, and what the need is made of. A view of its own,
/// so an alarm edit redraws this card only and nothing is resolved before the card is on screen.
struct TonightSleepCard: View {
    let day: String
    let need: TonightSleepNeed?
    let editAlarm: () -> Void
    @EnvironmentObject private var behavior: BehaviorStore
    // Never shown as they are: reading them makes the card follow a wake time chosen on the alarm screen.
    @AppStorage(WindDownNudge.wakeKey) private var storedWake: Int?
    @AppStorage(WindDownNudge.perDayWakeKey) private var storedPerDayWake: Data?

    var body: some View {
        let _ = (storedWake, storedPerDayWake)
        let plan = TonightSleepPlan(need: need, wake: wake)
        PerformancePanel {
            VStack(alignment: .leading, spacing: NoopMetrics.space3) {
                Label("Tonight’s sleep", systemImage: "moon").font(StrandFont.headline)
                HStack(alignment: .top, spacing: NoopMetrics.space3) {
                    moment(plan.bedtimeMinutes, symbol: "bed.double", title: String(localized: "Suggested bedtime"))
                    moment(plan.wake?.minutes, symbol: "alarm", title: String(localized: "Wake time"), state: state(plan.wake))
                }
                explanation(plan)
                Button(action: editAlarm) {
                    Label("Set or edit alarm", systemImage: "pencil")
                        .font(StrandFont.subhead).foregroundStyle(StrandPalette.textPrimary)
                        .frame(maxWidth: .infinity, minHeight: PerformanceDesign.controlDiameter)
                        .background(PerformanceActivityStyle.row, in: RoundedRectangle(cornerRadius: 10))
                }.buttonStyle(.plain)
            }
        }
    }

    private var wake: TonightSleepPlan.Wake? {
        guard let morning = TonightSleepPlan.comingMorning(after: day) else { return nil }
        let alarm = behavior.smartAlarmEnabled
            ? TonightSleepPlan.Alarm(minutes: behavior.smartAlarmMinutes, weekdays: behavior.smartAlarmWeekdays,
                                     overrides: WindDownNudge.perDayWakeOverrides,
                                     strapWillBuzz: AppModel.shared?.strapAlarmWillArm ?? false)
            : nil
        return TonightSleepPlan.wake(on: morning, alarm: alarm,
                                     chosen: { WindDownNudge.chosenWakeMinutes(forWeekday: $0) })
    }

    private struct WakeState {
        let text: String
        let color: Color
    }

    private func state(_ wake: TonightSleepPlan.Wake?) -> WakeState? {
        switch wake {
        case .alarm(_, true)?:
            return WakeState(text: String(localized: "Alarm set"), color: PerformanceDesign.recoveryHigh)
        case .alarm(_, false)?:
            return WakeState(text: String(localized: "Time saved, strap not armed"), color: PerformanceDesign.recoveryMedium)
        case .chosen?:
            return WakeState(text: String(localized: "Your chosen time"), color: StrandPalette.textSecondary)
        case nil:
            return nil
        }
    }

    private func moment(_ minute: Int?, symbol: String, title: String, state: WakeState? = nil) -> some View {
        VStack(alignment: .leading, spacing: NoopMetrics.space1) {
            HStack(spacing: NoopMetrics.space2) {
                Image(systemName: symbol).font(StrandFont.subhead).foregroundStyle(StrandPalette.textSecondary)
                    .accessibilityHidden(true)
                Text(minute.map(Self.clock) ?? "—").font(StrandFont.title2).monospacedDigit()
            }
            Text(title).font(StrandFont.footnote).foregroundStyle(StrandPalette.textSecondary)
            if let state {
                HStack(alignment: .firstTextBaseline, spacing: NoopMetrics.space1) {
                    Circle().fill(state.color).frame(width: 6, height: 6)
                    Text(state.text).fixedSize(horizontal: false, vertical: true)
                }
                .font(StrandFont.footnote).foregroundStyle(state.color)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }

    /// Why that much, from the user's own nights, and what is still missing.
    private func explanation(_ plan: TonightSleepPlan) -> some View {
        VStack(alignment: .leading, spacing: NoopMetrics.space1) {
            if let need {
                Text("Sleep need tonight: \(PerformanceFormat.duration(need.totalMinutes))").font(StrandFont.subhead)
                if need.debtMinutes >= 1 {
                    Text(verbatim: [String(localized: "Base need \(PerformanceFormat.duration(need.baseMinutes))"),
                                    String(localized: "Sleep debt to recover \(PerformanceFormat.duration(need.debtMinutes))")]
                        .joined(separator: " · "))
                }
                if !need.includesLastNight { Text("Last night is not counted yet.") }
                if plan.wake == nil { Text("Set your wake time to get a suggested bedtime.") }
            } else {
                Text("NROOP needs \(AnalyticsEngine.Rest.minNeedNights) recorded nights to know your sleep need.")
            }
        }
        .font(StrandFont.footnote).foregroundStyle(StrandPalette.textSecondary)
        .fixedSize(horizontal: false, vertical: true)
    }

    private static func clock(_ minute: Int) -> String {
        let date = Calendar.current.date(from: DateComponents(year: 2001, month: 1, day: 1,
                                                              hour: minute / 60, minute: minute % 60))
        return date.map { AppClock.hourMinute($0) } ?? "—"
    }
}
#endif
