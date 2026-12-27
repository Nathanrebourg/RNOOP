import SwiftUI
import StrandDesign
import StrandAnalytics

/// WHOOP-style "before you start" screen: live strap heart rate in its zone colour, strap battery,
/// quick sport switch, today's effort target guide, and GPS notice for distance sports.
/// Nothing is recorded until Start is tapped.
struct PreWorkoutView: View {
    @State private var selectedSport: String
    let onStart: (String) -> Void
    let onCancel: () -> Void
    @EnvironmentObject var model: AppModel
    @EnvironmentObject var live: LiveState
    @State private var showSportPicker = false

    init(sport: String, onStart: @escaping (String) -> Void, onCancel: @escaping () -> Void) {
        _selectedSport = State(initialValue: sport)
        self.onStart = onStart
        self.onCancel = onCancel
    }

    private var zoneSet: HRZoneSet { model.profile.hrZoneSet }

    private var currentZone: Int? {
        guard let bpm = model.bpm else { return nil }
        return zoneSet.zoneNumber(forBPM: Double(bpm))
    }

    private var ringColor: Color {
        guard let zone = currentZone else { return StrandPalette.textPrimary.opacity(0.12) }
        switch zone {
        case 1: return PerformanceDesign.effort
        case 2: return PerformanceDesign.recoveryHigh
        case 3: return PerformanceDesign.recoveryMedium
        case 4: return Color.orange
        case 5: return PerformanceDesign.recoveryLow
        default: return StrandPalette.textPrimary.opacity(0.22)
        }
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: NoopMetrics.space5) {
                    Button { showSportPicker = true } label: {
                        HStack(spacing: NoopMetrics.space1) {
                            Text(WorkoutSource.localizedSport(selectedSport).uppercased())
                                .font(StrandFont.headline).tracking(1)
                            Image(systemName: "chevron.down")
                                .font(StrandFont.footnote.weight(.semibold))
                        }
                        .foregroundStyle(StrandPalette.textPrimary)
                        .padding(.horizontal, NoopMetrics.space3)
                        .padding(.vertical, NoopMetrics.space2)
                        .background(Capsule().fill(NoopVisualStyle.borderHighlight.opacity(0.5)))
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Change activity")

                    liveHeartRate
                    effortGuide

                    if WorkoutCatalog.sport(named: selectedSport)?.isDistanceSport == true {
                        Label("Your route will be recorded if location is allowed.", systemImage: "location.fill")
                            .font(StrandFont.footnote)
                            .foregroundStyle(StrandPalette.textSecondary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }

                    Button { onStart(selectedSport) } label: {
                        Label("Start activity", systemImage: "play.fill")
                            .font(StrandFont.headline)
                            .frame(maxWidth: .infinity, minHeight: 52)
                            .foregroundStyle(.white)
                            .background(Capsule().fill(PerformanceDesign.effort))
                    }
                    .buttonStyle(.plain)

                    Text("Nothing is recorded until you start.")
                        .font(StrandFont.footnote).foregroundStyle(StrandPalette.textSecondary)
                }
                .padding(NoopMetrics.space4)
            }
            .onAppear { model.startRealtimeHR(for: .preWorkout) }
            .onDisappear { model.stopRealtimeHR(for: .preWorkout) }
            .workoutSelectionCover(isPresented: $showSportPicker) {
                StartWorkoutSheet { name in
                    selectedSport = name
                }
            }
            .navigationTitle(Text("Before you start"))
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel", action: onCancel) }
            }
        }
    }

    private var liveHeartRate: some View {
        VStack(spacing: NoopMetrics.space2) {
            ZStack {
                Circle().stroke(ringColor, lineWidth: 10)
                VStack(spacing: 2) {
                    Image(systemName: "heart.fill").foregroundStyle(PerformanceDesign.recoveryLow)
                    if let bpm = model.bpm {
                        Text(verbatim: "\(bpm)").font(StrandFont.display(64)).monospacedDigit()
                        Text("BPM").font(StrandFont.overline).foregroundStyle(StrandPalette.textSecondary)
                    } else {
                        Text(verbatim: "—").font(StrandFont.display(64))
                        Text("Waiting for your strap's heart rate…").font(StrandFont.footnote)
                            .foregroundStyle(StrandPalette.textSecondary).multilineTextAlignment(.center)
                    }
                    if let pct = live.batteryPct {
                        Label("\(Int(pct.rounded()))%", systemImage: "battery.100")
                            .font(StrandFont.caption)
                            .foregroundStyle(StrandPalette.textSecondary)
                            .padding(.top, 2)
                    }
                }
                .padding(.horizontal, NoopMetrics.space3)
            }
            .frame(width: 220, height: 220)

            if let zone = currentZone {
                Text(zone >= 1 ? String(localized: "Heart rate zone \(zone)") : String(localized: "Below Zone 1"))
                    .font(StrandFont.subhead)
                    .foregroundStyle(zone >= 1 ? ringColor : StrandPalette.textSecondary)
            }
            if !live.connected {
                Label("Strap not connected", systemImage: "antenna.radiowaves.left.and.right.slash")
                    .font(StrandFont.footnote).foregroundStyle(PerformanceDesign.recoveryMedium)
            }
        }
    }

    @ViewBuilder private var effortGuide: some View {
        EffortTargetProgressView(showsPicker: true)
    }
}
