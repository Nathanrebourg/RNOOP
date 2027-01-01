#if os(iOS)
import SwiftUI
import Charts
import StrandDesign
import StrandAnalytics
import WhoopStore

/// Native daily and pillar pages. No fixture values or score calculations live in this view.
struct PerformanceExperienceView: View {
    let initialContext: PerformanceContext
    var isRoot = false
    @EnvironmentObject private var repo: Repository
    @EnvironmentObject private var profile: ProfileStore
    /// NOT observed: LiveState publishes heart rate / R-R about once a second, which used to re-run this whole body.
    /// Leaves below observe it; async code here just reads the captured reference.
    @State private var liveBox = LiveStateBox()
    // Read without observing. Falls back to the app model when the capture leaf has not appeared yet, so a
    // pull-to-refresh right after launch still reaches the strap instead of silently doing nothing.
    private var liveRef: LiveState? { liveBox.state ?? AppModel.shared?.live }
    private var bleRef: BLEManager? { liveBox.ble ?? AppModel.shared?.ble }
    private var intelligenceRef: IntelligenceEngine? { liveBox.intelligence ?? AppModel.shared?.intelligence }
    private var routerRef: NavRouter? { liveBox.router }
    private var liveHistoryReady: Bool { liveRef?.historyReady ?? false }
    private var liveConnected: Bool { liveRef?.connected ?? false }
    private var liveBackfilling: Bool { liveRef?.backfilling ?? false }
    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var typeSize
    @StateObject private var model = PerformanceSnapshotModel()
    @AppStorage(UnitPrefs.systemKey) private var unitPreference = UnitSystem.metric.rawValue
    @AppStorage(UnitPrefs.temperatureKey) private var temperaturePreference = ""
    @AppStorage(UnitPrefs.skinTempDisplayKey) private var skinPreference = ""
    @AppStorage(UnitPrefs.effortScaleKey) private var effortPreference = EffortScale.whoop.rawValue
    @State private var day: String
    @State private var showCalendar = false
    @State private var recalcPhase: String?
    @State private var recalcResult: String?
    @State private var showSettings = false
    @State private var dataRevision = 0
    @State private var showDashboardEditor = false
    @State private var dashboardEditorDestination: TodayCustomizationDestination = .yourCards
    @State private var showCoachLauncher = false
    @State private var hydrationDisplay: String?
    @State private var showManualSleep = false
    @State private var editingSleep: SleepEditSelection?
    @State private var nightHeartRate: [HRBucket] = []
    /// "Sleep stress", estimated once when the night's heart rate loads (not in body).
    @State private var nightStressResult: NightStressEstimate.Result?
    /// Device + night the two values above belong to: a refresh of the same night keeps them on screen until
    /// the new readings arrive, and another night never shows them.
    @State private var nightHRKey = ""
    @State private var showManualWorkout = false
    /// 30-day averages of the figures NROOP works out itself. Only the Sleep and Effort pages show them.
    @State private var ownAverages: [String: Double] = [:]
    /// The plan week, prepared when its data changes (not in body). Workouts are missing until `planReady`.
    @State private var planRows: [WeeklyPlanDay] = []
    @State private var planWorkouts: [WorkoutRow] = []
    @State private var planReady = false
    @State private var stressTimeline: [DaytimeStress.HourPoint] = []
    /// Display-only 24 h stress points (includes night), used for the Home stress chart.
    @State private var stressFullDay: [DaytimeStress.HourPoint] = []
    @State private var stressActivityMaskedHours = 0
    @State private var stressLoaded = false
    /// Today's in-progress Effort, scored from the strap HR since the day began (nil below the scorer's minimum).
    @State private var liveEffort: Double?
    @AppStorage(NroopEffortTarget.storageKey) private var effortTargetsRaw = ""
    /// 5-minute HR buckets of the selected day for the "My day" activity timeline (one light read).
    @State private var dayHeartRate: [HRBucket] = []
    /// Plot-ready « Ma journée » points, prepared once when the buckets load (not in body).
    @State private var dayPoints: [TimelinePoint] = []
    /// Day + device the HR / stress state belongs to: a refresh of the same day keeps the old values on
    /// screen until the new ones arrive (no collapsing card, no scroll jump).
    @State private var dayHRKey = ""
    @State private var stressKey = ""
    /// Stress chart series, rebuilt only when its inputs change.
    @State private var stressSeries: DayStressSeries?
    /// « Ma journée » bands (sleep, workouts, NROOP detections), computed once per data change, not per body.
    @State private var daySpans: [TimelineSpan] = []
    /// Last night's 1-minute heart rate (today's home stress curve fills the night from it).
    /// Cached so the header does not re-walk the whole day history on every body evaluation.
    @State private var streakCurrent = 0
    @AppStorage(DayCycleMode.storageKey) private var dayCycleModeRaw = DayCycleMode.sleepOnset.rawValue
    @AppStorage(HydrationStore.enabledKey) private var hydrationEnabled = false
    @AppStorage(WeeklyPlanGoals.sleepMinutesKey) private var planSleepMinutes = 480
    @AppStorage(WeeklyPlanGoals.sleepNightsKey) private var planSleepNights = 0
    @AppStorage(WeeklyPlanGoals.workoutDaysKey) private var planWorkoutDays = 0
    @AppStorage(NroopPlanGoals.dailyStepsKey) private var planDailySteps = 0
    @AppStorage(NroopPlanGoals.stepsDaysKey) private var planStepsDays = 0
    @AppStorage(NroopPlanGoals.strengthMinutesKey) private var planStrengthMinutes = 0
    @AppStorage(DashboardCardPrefs.selectionKey) private var dashboardCardsRaw = ""
    @AppStorage(HostedCardPrefs.selectionKey) private var hostedCardsRaw = ""
    @AppStorage(TodayLayoutPrefs.orderKey) private var sectionOrderRaw = ""
    @AppStorage(TodayLayoutPrefs.hiddenKey) private var hiddenSectionsRaw = ""
    @AppStorage(KeyMetricPrefs.layoutKey) private var keyMetricsRaw = ""
    @AppStorage("today.keyMetricsDetailed") private var keyMetricsDetailed = false
    @AppStorage("today.keyMetricsWindowDays") private var keyMetricsWindowDays = 14

    init(context: PerformanceContext, isRoot: Bool = false) {
        self.initialContext = context
        self.isRoot = isRoot
        _day = State(initialValue: context.day)
    }
    init(domain: PerformanceContext.Domain, isRoot: Bool = true) {
        self.init(context: PerformanceContext(day: Repository.logicalDayKey(Date()), domain: domain)!, isRoot: isRoot)
    }
    private var context: PerformanceContext {
        PerformanceContext(day: day, domain: initialContext.domain, metric: initialContext.metric,
                           windowDays: initialContext.windowDays)!
    }
    /// The loaded capture, or the one another screen already made of this day: no spinner for data that is there.
    private var shown: PerformanceSnapshot? {
        if let loaded = model.snapshot, loaded.context == context { return loaded }
        return repo.performanceSnapshotCache.cached(repo: repo, context: context)
    }
    private var today: String { Repository.logicalDayKey(Date()) }
    private var loadID: String { context.id + "|" + repo.deviceId + "|" + String(dataRevision) + "|" + unitPreference + temperaturePreference + skinPreference + effortPreference }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: NoopMetrics.space4) {
                header.id(PerformanceDayNavigation.topID)
                if context.domain == .today {
                    Text(verbatim: "NROOP").font(StrandFont.rounded(PerformanceDesign.wordmarkSize, weight: .light))
                        .tracking(PerformanceDesign.brandTracking).frame(maxWidth: .infinity).padding(.vertical, NoopMetrics.space1)
                }
                if let snapshot = shown {
                    if snapshot.hadReadErrors {
                        PerformanceReadError { Task { await model.load(repo: repo, context: context) } }
                    }
                    contents(snapshot)
                } else {
                    ProgressView("Reading your measurements…").frame(maxWidth: .infinity).padding(.vertical, NoopMetrics.space8)
                }
                if context.domain != .today {
                    NavigationLink(value: TabRoute.metricExplorer) {
                        Label("Explore all metrics", systemImage: "chart.xyaxis.line").font(StrandFont.subhead)
                    }.padding(.vertical, NoopMetrics.space3)
                }
            }
            .padding(.horizontal, NoopMetrics.screenHPadding)
            .padding(.top, NoopMetrics.space2)
            .padding(.bottom, NoopMetrics.space6)
        }
        .modifier(PerformanceDayNavigation(day: $day, isRoot: isRoot, swipesDays: isRoot && context.domain == .today,
                                           refreshSeq: repo.refreshSeq, earliestDay: repo.freshness.earliestDay))
        .modifier(PerformanceHistoryTasks(repo: repo, domain: context.domain, day: day, today: today, revision: dataRevision,
                                          refreshSeq: repo.refreshSeq, averages: $ownAverages))
        .background(PerformanceBackground())
        .background(LiveStateCapture(box: liveBox))
        // WHOOP-style top scrim: scrolled cards never sit under the clock / Dynamic Island.
        .overlay(alignment: .top) { StatusBarScrim() }
        .toolbar(.hidden, for: .navigationBar)
        // Like the classic Today pull-to-sync: a pull asks the strap for its stored history, not just a UI reload.
        .refreshable {
            if liveHistoryReady { bleRef?.syncNow() }
            await repo.refresh(forceSnapshot: true)
        }
        .task(id: loadID) {
            liveBox.syncPerformanceContext(context)
            await model.load(repo: repo, context: context)
            await prepareDayBefore()
        }
        .onAppear { liveBox.syncPerformanceContext(context) }
        .onReceive(repo.performanceSnapshotCache.$revision) { dataRevision = $0 }
        .sheet(isPresented: $showCalendar) { calendar }
        .sheet(isPresented: $showSettings) { NavigationStack { SettingsView() } }
        .sheet(isPresented: $showManualWorkout) {
            ManualWorkoutSheet(editing: nil) { row, replacing in
                Task {
                    await repo.saveManualWorkout(row, replacing: replacing)
                    await intelligenceRef?.analyzeRecent()
                    await repo.refresh()
                }
            }
        }
        .sheet(isPresented: $showDashboardEditor) {
            TodayCustomizationSheet(initialDestination: dashboardEditorDestination, sectionOrderRaw: $sectionOrderRaw,
                hiddenSectionsRaw: $hiddenSectionsRaw, keyMetricsRaw: $keyMetricsRaw,
                keyMetricsDetailed: $keyMetricsDetailed, keyMetricsWindowDays: $keyMetricsWindowDays,
                dashboardCardsRaw: $dashboardCardsRaw, hostedCardsRaw: $hostedCardsRaw)
        }
        .sheet(isPresented: $showCoachLauncher) { CoachLauncherSheet() }
        .task(id: "stress|\(repo.deviceId)|\(dataRevision)|\(day)|\(context.domain.rawValue)|\(PuffinExperiment.stressPersonalBaselineEnabled)") {
            guard context.domain == .today || context.domain == .health else { return }
            let taskID = "stress|\(repo.deviceId)|\(dataRevision)|\(day)|\(PuffinExperiment.stressPersonalBaselineEnabled)"
            let key = "\(repo.deviceId)|\(day)"
            if stressKey != key { stressTimeline = []; stressFullDay = []; stressActivityMaskedHours = 0; stressLoaded = false; stressKey = key; liveBox.lastStressTask = nil }
            guard day == today else { stressTimeline = []; stressFullDay = []; stressLoaded = false; return }
            if let last = liveBox.lastStressTask, last.id == taskID, Date().timeIntervalSince(last.at) < 300, stressLoaded { return }
            let result = await StressDayCurve.today(repo: repo, personalBaseline: PuffinExperiment.stressPersonalBaselineEnabled,
                                                    dayStart: Repository.logicalDayStart(Date()))
            guard !Task.isCancelled else { return }
            let timeline = result?.result.timeline ?? []
            if stressTimeline != timeline { stressTimeline = timeline }
            let fullDay = result?.result.fullDayTimeline ?? []
            if stressFullDay != fullDay { stressFullDay = fullDay }
            let masked = result?.result.activityMaskedHours ?? 0
            if stressActivityMaskedHours != masked { stressActivityMaskedHours = masked }
            if !stressLoaded { stressLoaded = true }
            liveBox.lastStressTask = (taskID, Date())
        }
        .task(id: "spans|\(day)|\(stressFullDay.count)|\(stressFullDay.first?.startTs ?? 0)|\(stressFullDay.last?.startTs ?? 0)|\(stressFullDay.last?.level ?? -1)|\(dayHeartRate.count)|\(dayHeartRate.last?.ts ?? 0)|\(model.snapshot?.night?.session.effectiveStartTs ?? 0)|\(model.snapshot?.night?.session.endTs ?? 0)|\(model.snapshot?.workouts.count ?? 0)|\(model.snapshot?.sleepSessions.count ?? 0)") {
            guard let snapshot = model.snapshot, snapshot.context == context else { return }
            let spans = timelineSpans(snapshot)
            if daySpans.map(\.id) != spans.map(\.id) || daySpans.map(\.end) != spans.map(\.end) { daySpans = spans }
            guard day == today else { if stressSeries != nil { stressSeries = nil }; return }
            let dayStart = PerformanceSnapshotModel.localNoon(day).map { Calendar.current.startOfDay(for: $0) } ?? Date()
            // Only sleep is a band (the same sleep spans « Ma journée » draws). The curve runs through it
            // with real HR/HRV scores, while sleep hours stay excluded from the Low / Medium / High totals.
            let bands = spans.filter { $0.kind == .sleep }.map { span in
                DayStressSeries.Span(start: span.start, end: span.end, kind: .sleep, symbol: "moon.fill")
            }
            let series = DayStressSeries.build(timeline: stressFullDay, bands: bands, dayStart: dayStart,
                                               now: StressDayCurve.lastSecond(of: dayStart, now: Date()))
            if stressSeries != series { stressSeries = series }
        }
        .task(id: "streak|\(repo.deviceId)|\(repo.refreshSeq)|\(repo.days.count)|\(today)") {
            let days = repo.days
            streakCurrent = StreakCalculator.streaks(dayKeys: days.map { $0.day },
                                                     qualified: days.map { $0.recovery != nil }, today: today).current
        }
        .task(id: "liveEffort|\(repo.deviceId)|\(repo.refreshSeq)|\(day)|\(dayCycleModeRaw)") {
            guard day == today, context.domain == .today || context.domain == .effort else { liveEffort = nil; return }
            let taskID = "liveEffort|\(repo.deviceId)|\(repo.refreshSeq)|\(day)|\(dayCycleModeRaw)"
            if let last = liveBox.lastLiveEffortTask, last.id == taskID {
                let elapsed = Date().timeIntervalSince(last.at)
                if elapsed < 180 {
                    try? await Task.sleep(nanoseconds: UInt64((180 - elapsed) * 1_000_000_000))
                }
            }
            // Like WHOOP, the Effort ring builds up during the day; re-read every few minutes while visible.
            while !Task.isCancelled {
                let value = await computeLiveEffort()
                guard !Task.isCancelled else { return }
                if liveEffort != value { liveEffort = value }
                liveBox.lastLiveEffortTask = (taskID, Date())
                try? await Task.sleep(nanoseconds: 180 * 1_000_000_000)
            }
        }
        .task(id: "dayHR|\(repo.deviceId)|\(repo.refreshSeq)|\(day)|\(context.domain.rawValue)|\(model.snapshot?.night?.session.endTs ?? 0)") {
            let key = "\(repo.deviceId)|\(day)|\(context.domain.rawValue)"
            let taskID = "dayHR|\(repo.deviceId)|\(repo.refreshSeq)|\(day)|\(context.domain.rawValue)|\(model.snapshot?.night?.session.endTs ?? 0)"
            if dayHRKey != key { dayHeartRate = []; dayPoints = []; dayHRKey = key; liveBox.lastDayHRTask = nil }
            guard context.domain == .today, let noon = PerformanceSnapshotModel.localNoon(day) else { return }
            if let last = liveBox.lastDayHRTask, last.id == taskID, Date().timeIntervalSince(last.at) < 300, !dayPoints.isEmpty { return }
            let start = Calendar.current.startOfDay(for: noon)
            let end = min(Date(), Calendar.current.date(byAdding: .day, value: 1, to: start) ?? Date())
            let buckets = await repo.hrBuckets(from: Int(start.timeIntervalSince1970), to: Int(end.timeIntervalSince1970), bucketSeconds: 300)
            guard !Task.isCancelled else { return }
            let sorted = buckets.sorted { $0.ts < $1.ts }
            liveBox.lastDayHRTask = (taskID, Date())
            guard sorted != dayHeartRate else { return }
            dayHeartRate = sorted
            dayPoints = sorted.filter { $0.bpm.isFinite && $0.bpm > 0 }
                .map { TimelinePoint(date: Date(timeIntervalSince1970: TimeInterval($0.ts)), bpm: $0.bpm) }
        }
        // Keyed on the CALENDAR day: the plan week turns at midnight, not at Today's 04:00 rollover.
        .task(id: "plan|\(repo.deviceId)|\(repo.refreshSeq)|\(Repository.localDayKey(Date()))|\(context.domain.rawValue)") {
            guard context.domain == .today else { return }
            let scopeKey = "\(repo.deviceId)|\(today)"
            if liveBox.lastPlanKey != scopeKey { planReady = false; liveBox.lastPlanKey = scopeKey }
            if !planReady { planRows = WeeklyPlanSource.rows(days: Array(repo.days.suffix(14)), workouts: [], now: Date()) }
            let workouts = await repo.workoutRows(days: 8)
            guard !Task.isCancelled else { return }
            planWorkouts = workouts
            let rows = WeeklyPlanSource.rows(days: Array(repo.days.suffix(14)), workouts: workouts, now: Date())
            if planRows != rows { planRows = rows }
            if !planReady { planReady = true }
        }
        .task(id: "hydration|\(repo.deviceId)|\(repo.hydrationSeq)|\(hydrationEnabled)|\(profile.sex)|\(day)|\(dataRevision)|\(dashboardCardsRaw)") {
            let scopeKey = "\(repo.deviceId)|\(day)"
            if liveBox.lastHydrationKey != scopeKey { hydrationDisplay = nil; liveBox.lastHydrationKey = scopeKey }
            guard context.domain == .today, day == today, hydrationEnabled,
                  DashboardCardPrefs.decodeEnabled(dashboardCardsRaw).contains(.hydration),
                  let store = await repo.storeHandle() else {
                if hydrationDisplay != nil { hydrationDisplay = nil }
                return
            }
            do {
                let manual = try await store.metricSeries(deviceId: HydrationStore.sourceId, key: HydrationStore.key, from: day, to: day)
                let imported = try await store.metricSeries(deviceId: HydrationStore.sourceId, key: HydrationStore.importedKey, from: day, to: day)
                let total = (manual.first?.value ?? 0) + (imported.first?.value ?? 0)
                guard !Task.isCancelled, total.isFinite, total >= 0 else { return }
                let formatted = HydrationGoal.cardValueString(totalML: total, goalML: repo.hydrationGoalML(profileSex: profile.sex))
                if hydrationDisplay != formatted { hydrationDisplay = formatted }
            } catch {
                if hydrationDisplay != nil { hydrationDisplay = nil }
            }
        }
    }

    @ViewBuilder private var header: some View {
        if context.domain == .today { dailyHeader }
        else { secondaryHeader }
    }

    private var dailyHeader: some View {
        HStack(spacing: NoopMetrics.space1) {
            Button { showSettings = true } label: {
                ProfileAvatarView(imageData: profile.avatarImageData, size: 36)
                    .frame(width: PerformanceDesign.controlDiameter, height: PerformanceDesign.controlDiameter)
            }.accessibilityLabel("Profile and settings")
            Label("\(streakCurrent)", systemImage: "flame.fill")
                .font(StrandFont.caption).monospacedDigit()
                .accessibilityLabel("\(streakCurrent) days in a row")
            Spacer(minLength: 0)
            HStack(spacing: 0) {
                Button { shiftDay(-1) } label: { Image(systemName: "chevron.left").frame(width: PerformanceDesign.controlDiameter, height: PerformanceDesign.controlDiameter) }.accessibilityLabel("Previous day")
                Button { showCalendar = true } label: {
                    Text(day == today ? String(localized: "Today") : carriedDayLabel(day)).font(StrandFont.caption).lineLimit(1).minimumScaleFactor(0.75)
                }.frame(minHeight: PerformanceDesign.controlDiameter).accessibilityLabel(PerformanceFormat.date(day))
                Button { shiftDay(1) } label: { Image(systemName: "chevron.right").frame(width: PerformanceDesign.controlDiameter, height: PerformanceDesign.controlDiameter) }.disabled(day >= today).accessibilityLabel("Next day")
            }.background(StrandPalette.textPrimary.opacity(0.035), in: Capsule())
            Spacer(minLength: 0)
            Button { routerRef?.openDevices() } label: {
                StrapBatteryLeaf(box: liveBox)
                    .frame(minWidth: PerformanceDesign.controlDiameter, minHeight: PerformanceDesign.controlDiameter)
            }.accessibilityLabel("Manage devices")
        }.foregroundStyle(StrandPalette.textPrimary).font(StrandFont.caption)
    }

    private var secondaryHeader: some View {
        VStack(spacing: NoopMetrics.space2) {
            HStack {
                Button {
                    if isRoot { showSettings = true } else { dismiss() }
                } label: {
                    Image(systemName: isRoot ? "person.crop.circle" : "chevron.left")
                        .font(StrandFont.headline)
                        .frame(width: PerformanceDesign.controlDiameter, height: PerformanceDesign.controlDiameter)
                }.accessibilityLabel(isRoot ? "Profile and settings" : "Back")
                Spacer(minLength: NoopMetrics.space1)
                if context.domain != .today { Text(context.domain.title.uppercased()).font(StrandFont.overline).tracking(PerformanceDesign.labelTracking) }
                else { Text(day == today ? String(localized: "Today") : String(localized: "Selected day")).font(StrandFont.subhead) }
                Spacer(minLength: NoopMetrics.space1)
                Button { routerRef?.openDevices() } label: {
                    Image(systemName: "applewatch").font(StrandFont.headline)
                        .frame(width: PerformanceDesign.controlDiameter, height: PerformanceDesign.controlDiameter)
                }.accessibilityLabel("Manage devices")
            }
            HStack(spacing: NoopMetrics.space1) {
                Button { shiftDay(-1) } label: { Image(systemName: "chevron.left").frame(width: PerformanceDesign.controlDiameter, height: PerformanceDesign.controlDiameter) }
                    .accessibilityLabel("Previous day")
                Button { showCalendar = true } label: {
                    Text(PerformanceFormat.date(day)).font(StrandFont.caption).multilineTextAlignment(.center)
                }.frame(maxWidth: .infinity, minHeight: PerformanceDesign.controlDiameter)
                Button { shiftDay(1) } label: { Image(systemName: "chevron.right").frame(width: PerformanceDesign.controlDiameter, height: PerformanceDesign.controlDiameter) }
                    .disabled(day >= today).accessibilityLabel("Next day")
            }.font(StrandFont.caption).foregroundStyle(StrandPalette.textSecondary)
        }.foregroundStyle(StrandPalette.textPrimary)
    }

    private var calendar: some View {
        NavigationStack {
            DatePicker("Choose a day", selection: Binding(get: {
                PerformanceSnapshotModel.localNoon(day) ?? Date()
            }, set: { value in
                let key = Repository.localDayKey(value)
                day = min(today, key)
                showCalendar = false
            }), in: ...Date(), displayedComponents: .date)
            .datePickerStyle(.graphical).padding(NoopMetrics.space4)
            .navigationTitle("Choose a day")
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Done") { showCalendar = false } } }
        }.presentationDetents([.medium])
    }

    /// One day back is the usual next step, so its page is made while this one is being read.
    private func prepareDayBefore() async {
        guard isRoot, context.domain == .today else { return }
        try? await Task.sleep(nanoseconds: 800_000_000)
        guard !Task.isCancelled,
              let before = PerformanceContext(day: context.shiftedDay(by: -1), domain: .today) else { return }
        _ = await repo.performanceSnapshotCache.value(repo: repo, context: before)
    }

    private func shiftDay(_ offset: Int) { day = min(today, context.shiftedDay(by: offset)) }

    @ViewBuilder private func contents(_ snapshot: PerformanceSnapshot) -> some View {
        switch context.domain {
        case .today: todayContents(snapshot)
        case .sleep, .recovery, .effort:
            DatedPerformanceScoreRing(domain: context.domain, value: displayedScore(context.domain, snapshot), large: true,
                                      target: ringTarget(context.domain, snapshot))
                .frame(maxWidth: .infinity).padding(.vertical, NoopMetrics.space3)
            if context.domain == .effort, isLiveEffort(snapshot) { liveEffortCaption }
            if displayedScore(context.domain, snapshot) == nil { emptyState }
            pillarContents(snapshot)
        case .health: healthContents(snapshot)
        case .activities: activitiesContents(snapshot)
        case .trend: EmptyView()
        }
    }

    private func todayContents(_ snapshot: PerformanceSnapshot) -> some View {
        // Lazy: cards below the fold (charts, lists) are only built and laid out when scrolled to.
        LazyVStack(alignment: .leading, spacing: NoopMetrics.space5) {
            let layout = typeSize.isAccessibilitySize ? AnyLayout(VStackLayout(spacing: NoopMetrics.space5)) : AnyLayout(HStackLayout(spacing: NoopMetrics.space2))
            layout {
                ForEach([PerformanceContext.Domain.sleep, .recovery, .effort], id: \.self) { domain in
                    NavigationLink(value: TabRoute.performance(PerformanceContext(day: day, domain: domain)!)) {
                        let current = displayedScore(domain, snapshot)
                        // WHOOP keeps the last computed cycle visible until the new one is scored.
                        let carried = current == nil && day == today ? snapshot.latestPrior(domain.metricKey) : nil
                        VStack(spacing: NoopMetrics.space2) {
                            DatedPerformanceScoreRing(domain: domain, value: current ?? carried?.value,
                                                      target: ringTarget(domain, snapshot))
                                .opacity(carried == nil ? 1 : 0.6)
                            Text(domain.title.uppercased()).font(StrandFont.overline).tracking(PerformanceDesign.labelTracking)
                            if domain == .effort, carried == nil, isLiveEffort(snapshot) {
                                Text("In progress").font(StrandFont.caption).foregroundStyle(StrandPalette.textSecondary)
                                    .lineLimit(1).minimumScaleFactor(0.75)
                            }
                            if let carried {
                                Text(carriedDayLabel(carried.day))
                                    .font(StrandFont.caption).foregroundStyle(StrandPalette.textSecondary)
                                    .lineLimit(1).minimumScaleFactor(0.75)
                            }
                        }.frame(maxWidth: .infinity).foregroundStyle(StrandPalette.textPrimary)
                    }.buttonStyle(.plain)
                }
            }
            if day == today { HealthAlertBanner(); ActiveWorkoutIndicatorSection() }
            if day == today, [PerformanceContext.Domain.sleep, .recovery, .effort].contains(where: { displayedScore($0, snapshot) == nil }) {
                unscoredTodayStatus(snapshot)
            }
            // One layout only: ViewThatFits built (and measured) the stress chart twice on every pass.
            VStack(spacing: NoopMetrics.space3) { healthMonitor(snapshot); stressMonitor(snapshot) }
            dayTimeline(snapshot)
            ageSummary(snapshot)
            homeMeasurements(snapshot)
            HStack { Text(String(localized: "My Day")).font(StrandFont.title2); Spacer(); Button { routerRef?.requestQuickActions() } label: { Image(systemName: "plus").frame(width: PerformanceDesign.controlDiameter, height: PerformanceDesign.controlDiameter) }.accessibilityLabel("Quick actions") }
            DailyOutlookCard(day: day, isToday: day == today,
                             sleep: snapshot.value("sleep_total_min"),
                             sleepShare: snapshot.value("hours_vs_needed_pct"),
                             recovery: snapshot.value("recovery"),
                             recoveryBaseline: snapshot.baselines["recovery"],
                             effort: displayedScore(.effort, snapshot),
                             fallback: dailyOutlook(snapshot))
            PerformanceCoachLink(context: context)
            NavigationLink(value: TabRoute.workouts) { Label("All activities", systemImage: "figure.run").font(StrandFont.subhead) }
            activityList(snapshot, includeSleep: true)
            if day == today {
                TonightSleepCard(day: day, need: snapshot.tonightNeed) { routerRef?.openAlarms() }
                JournalReminderCard(showsBehaviorInsights: true)
                weeklyPlan(snapshot)
                dashboard(snapshot)
                PerformanceHostedCards(rawSelection: hostedCardsRaw, day: day, revision: dataRevision,
                    stressTimeline: stressTimeline, stressActivityMaskedHours: stressActivityMaskedHours) {
                    dashboardEditorDestination = .addedCards
                    showDashboardEditor = true
                }
            }
        }
    }

    /// Why today's cycle has no score yet, read from real state only, plus a manual sync + re-score.
    private func unscoredTodayStatus(_ snapshot: PerformanceSnapshot) -> some View {
        let nightDetected = snapshot.night != nil || !snapshot.sleepSessions.isEmpty
        return PerformancePanel {
            VStack(alignment: .leading, spacing: NoopMetrics.space2) {
                UnscoredReasonLabel(nightDetected: nightDetected)
                RecalcStatusLeaf(recalcPhase: recalcPhase, recalcResult: recalcResult) {
                    Task { await recalculateToday() }
                }
            }
        }
    }

    /// Waits (polling once a second) while the scoring engine is busy; returns whether it is still busy at the limit.
    private func waitWhileComputing(seconds: Int) async -> Bool {
        var waited = 0
        try? await Task.sleep(nanoseconds: 1_000_000_000)
        while (intelligenceRef?.computing ?? false) && waited < seconds {
            try? await Task.sleep(nanoseconds: 1_000_000_000)
            waited += 1
        }
        return intelligenceRef?.computing ?? false
    }

    /// "Recalculer aujourd'hui": waits for the strap sync to finish (90 s at most), then forces the scoring
    /// pass (waiting out one already running), then reports what was actually found. Real values only.
    private func recalculateToday() async {
        recalcResult = nil
        defer { recalcPhase = nil }
        // 1. Strap sync.
        let syncNote: String
        if liveConnected && liveHistoryReady {
            recalcPhase = String(localized: "Syncing last night from the strap…")
            bleRef?.syncNow()
            var elapsed = 0
            while !liveBackfilling && elapsed < 6 {
                try? await Task.sleep(nanoseconds: 1_000_000_000); elapsed += 1
            }
            let started = liveBackfilling
            while liveBackfilling && elapsed < 90 {
                try? await Task.sleep(nanoseconds: 1_000_000_000); elapsed += 1
            }
            if liveBackfilling {
                syncNote = String(localized: "Strap sync still running after 90 s.")
            } else if started {
                syncNote = String(localized: "Strap sync finished.")
            } else {
                syncNote = String(localized: "The strap did not start a new sync.")
            }
        } else {
            syncNote = String(localized: "Strap not connected, no sync was possible.")
        }
        // 2. Scoring pass: let a running one finish, force ours, then let any queued follow-up finish.
        recalcPhase = String(localized: "Calculating today's scores…")
        _ = await waitWhileComputing(seconds: 60)
        await intelligenceRef?.analyzeRecent(triggerLabel: "today-recalculate")
        _ = await waitWhileComputing(seconds: 60)
        await repo.refresh()
        await model.load(repo: repo, context: context)
        // 3. One real result line.
        let snap = model.snapshot
        let nightMinutes = snap?.value("sleep_total_min")
        let night: String
        if let minutes = nightMinutes, minutes > 0, snap?.value("recovery") != nil {
            let m = Int(minutes.rounded())
            night = String(localized: "Night found: \(m / 60) h \(m % 60) min of sleep, scores updated.")
        } else if let minutes = nightMinutes, minutes > 0 {
            let m = Int(minutes.rounded())
            night = String(localized: "Night found: \(m / 60) h \(m % 60) min of sleep, but recovery is not calculated.")
        } else {
            let cal = Calendar.current
            let startOfDay = Int(cal.startOfDay(for: Date()).timeIntervalSince1970)
            let from = startOfDay - 4 * 3600
            let to = min(startOfDay + 12 * 3600, Int(Date().timeIntervalSince1970))
            let count = await repo.hrSamples(from: from, to: to, limit: 400_000).count
            night = String(localized: "Night not found: \(count) heart-rate readings between 8 pm and 12 pm.")
        }
        recalcResult = night + " " + syncNote
    }

    /// "Yesterday" for the previous day, otherwise a short weekday/date of the carried score.
    private func carriedDayLabel(_ key: String) -> String {
        if key == context.shiftedDay(by: -1) { return String(localized: "Yesterday") }
        guard let date = PerformanceContext.date(key) else { return key }
        return date.formatted(.dateTime.weekday(.abbreviated).day().month(.abbreviated).locale(AppClock.activeLocale))
    }

    /// Effort target on the stored 0–100 axis for the ring marker (whoop scale, today only).
    private func ringTarget(_ domain: PerformanceContext.Domain, _ snapshot: PerformanceSnapshot) -> Double? {
        guard domain == .effort, day == today, PerformanceFormat.effortScale == .whoop,
              let target = NroopEffortTarget.value(day: day, raw: effortTargetsRaw, recovery: snapshot.value("recovery")) else { return nil }
        return target / UnitFormatter.effortScaleFactor
    }

    /// The stored score, except today's Effort: max(stored, live) exactly like the classic Today screen.
    private func displayedScore(_ domain: PerformanceContext.Domain, _ snapshot: PerformanceSnapshot) -> Double? {
        let stored = snapshot.value(domain.metricKey)
        guard domain == .effort, day == today else { return stored }
        return StrainScorer.effectiveEffort(live: liveEffort, stored: stored)
    }

    private func isLiveEffort(_ snapshot: PerformanceSnapshot) -> Bool {
        guard day == today, let liveEffort else { return false }
        guard let stored = snapshot.value("strain") else { return true }
        return liveEffort > stored
    }

    private var liveEffortCaption: some View {
        Label("Effort in progress, measured since the start of your day", systemImage: "dot.radiowaves.left.and.right")
            .font(StrandFont.footnote).foregroundStyle(StrandPalette.textSecondary)
            .frame(maxWidth: .infinity)
    }

    /// Same window and parameters as the classic Today live Effort (LiquidTodayView, #1001/#2460).
    private func computeLiveEffort() async -> Double? {
        guard let noon = PerformanceSnapshotModel.localNoon(today) else { return nil }
        let calendar = Calendar.current
        var from = Int(calendar.startOfDay(for: noon).timeIntervalSince1970)
        if DayCycleMode.persisted(dayCycleModeRaw) == .sleepOnset {
            let markers = await repo.exploreSeries(key: DayCycleIntelligenceIntegration.onsetKey, source: Repository.whoopSource)
            if let onset = markers.last(where: { $0.day == today }), onset.value.isFinite, onset.value > 0 {
                from = Int(onset.value)
            }
        }
        let to = max(from, Int(Date().timeIntervalSince1970))
        let samples = await repo.hrSamples(from: from, to: to, limit: 200_000)
        guard !samples.isEmpty else { return nil }
        let maxHR = profile.effortHRmax
        let restHR = repo.days.first(where: { $0.day == today })?.restingHr.map(Double.init) ?? StrainScorer.defaultRestingHR
        let method = PuffinExperiment.effortMethod
        let sex = profile.sex
        return await Task.detached(priority: .utility) {
            StrainScorer.strain(samples, maxHR: maxHR, restingHR: restHR, method: method, sex: sex)
        }.value
    }

    private func dailyOutlook(_ snapshot: PerformanceSnapshot) -> String {
        var facts: [String] = []
        if let sleep = snapshot.value("sleep_performance") {
            facts.append(String(localized: "sleep performance \(PerformanceFormat.value("sleep_performance", sleep))"))
        }
        if let recovery = snapshot.value("recovery") {
            facts.append(String(localized: "recovery \(PerformanceFormat.value("recovery", recovery))"))
        }
        if let effort = displayedScore(.effort, snapshot) {
            facts.append(String(localized: "effort \(PerformanceFormat.effort(effort))"))
        }
        if let debt = snapshot.value("sleep_debt_min") {
            facts.append(String(localized: "sleep debt \(PerformanceFormat.duration(debt))"))
        }
        if !snapshot.workouts.isEmpty {
            let count = snapshot.workouts.count
            facts.append(count == 1 ? String(localized: "one recorded workout") :
                            String(localized: "\(count) recorded workouts"))
        }
        guard !facts.isEmpty else { return String(localized: "No daily scores or workouts available yet.") }
        let formatter = ListFormatter()
        formatter.locale = AppClock.activeLocale
        let summary = formatter.string(from: facts) ?? facts.joined(separator: ", ")
        return String(localized: "Recorded for this day: \(summary).")
    }

    /// One real daily value per day key for the plan week (steps: Apple/strap merged, then strap estimate).
    private func planDailyValue(_ snapshot: PerformanceSnapshot, keys: [String], day key: String) -> Double? {
        for metric in keys {
            if let value = snapshot.series[metric]?.first(where: { $0.day == key })?.value, value.isFinite { return value }
        }
        return nil
    }

    private func weeklyPlan(_ snapshot: PerformanceSnapshot) -> some View {
        let goals = WeeklyPlanGoals(sleepMinutes: planSleepMinutes, sleepNights: planSleepNights, workoutDays: planWorkoutDays)
        let rows = planRows
        var stepsByDay: [String: Double] = [:]
        var importedStrengthByDay: [String: Double] = [:]
        for row in rows where !row.isFuture {
            if let v = planDailyValue(snapshot, keys: ["steps", "steps_est"], day: row.day) { stepsByDay[row.day] = v }
            if let v = planDailyValue(snapshot, keys: ["strength_min"], day: row.day) { importedStrengthByDay[row.day] = v }
        }
        let summary = WeeklyPlanSummary.build(
            rows: rows, goals: goals, dailyStepsGoal: planDailySteps, stepsDaysGoal: planStepsDays,
            strengthMinutesGoal: planStrengthMinutes, stepsByDay: stepsByDay,
            importedStrengthByDay: importedStrengthByDay, workouts: planWorkouts, workoutsReady: planReady)
        let progress = WeeklyPlanEngine.progress(rows: rows, goals: goals)
        let stepDays = summary.stepDays
        let strength = summary.strengthMinutes
        let percent = summary.percent
        let daysLeft = summary.daysLeft
        return NavigationLink { WeeklyPlanView().modifier(PerformanceLegacyContextReset()) } label: {
            PerformancePanel {
                VStack(alignment: .leading, spacing: NoopMetrics.space3) {
                    HStack { Text(String(localized: "My plan")).font(StrandFont.headline); Spacer(); Image(systemName: "pencil") }
                    if let percent, !rows.isEmpty {
                        HStack(alignment: .firstTextBaseline) {
                            Text(verbatim: "\(percent) %").font(StrandFont.title2).monospacedDigit()
                            Text("accomplished").font(StrandFont.subhead).foregroundStyle(StrandPalette.textSecondary)
                            Spacer()
                            Text(daysLeft == 1 ? String(localized: "Last day") : String(localized: "\(daysLeft) days left"))
                                .font(StrandFont.footnote).foregroundStyle(StrandPalette.textSecondary)
                        }
                        ProgressView(value: Double(percent), total: 100).tint(PerformanceDesign.recoveryHigh)
                    }
                    if goals.sleepNights > 0 {
                        Text("Sleep nights: \(progress.sleepNights) / \(goals.sleepNights)").font(StrandFont.subhead).monospacedDigit()
                        ProgressView(value: Double(min(progress.sleepNights, goals.sleepNights)), total: Double(goals.sleepNights))
                    }
                    if goals.workoutDays > 0 && planReady {
                        Text("Workout days: \(progress.workoutDays) / \(goals.workoutDays)").font(StrandFont.subhead).monospacedDigit()
                        ProgressView(value: Double(min(progress.workoutDays, goals.workoutDays)), total: Double(goals.workoutDays))
                    }
                    if planDailySteps > 0 && planStepsDays > 0 {
                        Text("Days at \(planDailySteps) steps: \(stepDays) / \(planStepsDays)").font(StrandFont.subhead).monospacedDigit()
                        ProgressView(value: Double(min(stepDays, planStepsDays)), total: Double(planStepsDays))
                    }
                    if planStrengthMinutes > 0 && planReady {
                        Text("Strength: \(Int(strength.rounded())) / \(planStrengthMinutes) min").font(StrandFont.subhead).monospacedDigit()
                        ProgressView(value: min(strength, Double(planStrengthMinutes)), total: Double(planStrengthMinutes))
                    }
                    if goals.sleepNights == 0 && goals.workoutDays == 0 && (planDailySteps == 0 || planStepsDays == 0) && planStrengthMinutes == 0 {
                        Text("Choose your weekly sleep and activity goals.").font(StrandFont.subhead).foregroundStyle(StrandPalette.textSecondary)
                    }
                }
            }
        }.buttonStyle(.plain).foregroundStyle(StrandPalette.textPrimary)
    }

    private func dashboard(_ snapshot: PerformanceSnapshot) -> some View {
        let cards = DashboardCardPrefs.decodeEnabled(dashboardCardsRaw).filter { hydrationEnabled || $0 != .hydration }
        return VStack(alignment: .leading, spacing: NoopMetrics.space3) {
            HStack {
                Text(String(localized: "My dashboard")).font(StrandFont.headline)
                Spacer()
                Button("Customize") {
                    dashboardEditorDestination = .yourCards
                    showDashboardEditor = true
                }.font(StrandFont.caption)
            }
            PerformancePanel {
                VStack(spacing: 0) {
                    ForEach(cards) { card in
                        dashboardCardRow(card, snapshot: snapshot)
                        if card != cards.last { Divider() }
                    }
                    if cards.isEmpty { Text("Choose metrics to show here.").font(StrandFont.subhead) }
                }
            }
        }
    }

    @ViewBuilder private func dashboardCardRow(_ card: DashboardCard, snapshot: PerformanceSnapshot) -> some View {
        switch PerformanceDashboardPolicy.destination(for: card) {
        case .metric(let key):
            dashboardMetricRow(card, key: key, snapshot: snapshot)
        case .stepsAverage:
            RollingStepsAverageCard(day: day)
        case .hydration:
            NavigationLink(value: TabRoute.hydration) {
                PerformanceMeasureRow(title: card.title, value: hydrationDisplay ?? "—", caption: card.subtitle, symbol: card.icon)
            }.buttonStyle(.plain)
        case .coupled:
            NavigationLink(value: TabRoute.coupled) {
                PerformanceMeasureRow(title: card.title, value: "", caption: card.subtitle, symbol: card.icon)
            }.buttonStyle(.plain)
        case .coach:
            Button { showCoachLauncher = true } label: {
                PerformanceMeasureRow(title: card.title, value: "", caption: card.subtitle, symbol: card.icon)
            }.buttonStyle(.plain)
        }
    }

    private func dashboardMetricRow(_ card: DashboardCard, key: String, snapshot: PerformanceSnapshot) -> some View {
        let age = key == "fitness_age" || key == "vitality" ? agePoint(snapshot, key: key) : nil
        let vo2 = key == "vo2max" ? vo2Point(snapshot) : nil
        let steps = key == "steps" ? stepsPoint(snapshot) : nil
        let oxygen = key == "spo2" ? PerformanceHomeData.importedOxygen(snapshot.series["spo2_imported"] ?? [], on: day) : nil
        let formatKey = vo2?.sourceKey == "vo2max_est" ? "vo2max_est" : key
        let value = key == "stress" ? snapshot.stress :
            (key == "fitness_age" || key == "vitality" ? age?.value :
                (key == "vo2max" ? vo2?.value : (key == "steps" ? steps?.value :
                    (key == "spo2" ? oxygen?.value : snapshot.value(key)))))
        let caption: String
        if key == "fitness_age" || key == "vitality" {
            caption = age.map { PerformanceFormat.date($0.day) } ?? String(localized: "Measurement unavailable")
        } else if key == "vo2max" {
            caption = measurementCaption(vo2?.value, note: formatKey == "vo2max_est" ? String(localized: "Estimate") : nil,
                                         measuredDay: vo2?.day)
        } else if key == "active_kcal" {
            caption = measurementCaption(value, note: String(localized: "Estimate"))
        } else if key == "steps" {
            caption = measurementCaption(value, note: steps?.sourceKey == "steps_est" ? String(localized: "Estimate") : nil)
        } else if key == "resp_rate", snapshot.source(key)?.hasSuffix("-noop") == true {
            caption = measurementCaption(value, note: String(localized: "Estimate"))
        } else if key == "spo2" {
            caption = oxygen == nil ? String(localized: "Not available via Bluetooth") :
                [String(localized: "Imported"), String(localized: "Not available via Bluetooth")].joined(separator: " · ")
        } else {
            caption = card.subtitle
        }
        let route: TabRoute
        switch key {
        case "vo2max", "active_kcal", "spo2": route = .health
        case "steps": route = .metricSourced(key: "steps", source: MetricCatalog.combinedStepsSource)
        default: route = .performance(PerformanceContext(day: day, domain: .trend, metric: key)!)
        }
        return NavigationLink(value: route) {
            PerformanceMeasureRow(title: card.title, value: key == "vo2max" ? vo2Value(value) : PerformanceFormat.value(formatKey, value),
                                  caption: caption, symbol: card.icon,
                                  baseline: snapshot.baselines[key].map { String(localized: "30-day avg \(PerformanceFormat.value(key, $0))") },
                                  direction: Self.direction(value, snapshot.baselines[key]),
                                  spark: weekPoints(snapshot, key: key).map(\.value))
        }.buttonStyle(.plain)
    }

    private func healthMonitor(_ snapshot: PerformanceSnapshot) -> some View {
        NavigationLink(value: TabRoute.performance(PerformanceContext(day: day, domain: .health)!)) {
            PerformancePanel {
                VStack(alignment: .leading, spacing: NoopMetrics.space1) {
                    Label("Health Monitor", systemImage: "heart.text.square").font(StrandFont.overline)
                    Text(snapshot.personalVitals.isEmpty ? "—/4" : "\(snapshot.inPersonalRange)/4").font(StrandFont.title2).monospacedDigit()
                    Text(snapshot.personalVitals.isEmpty ? String(localized: "Learning your personal reference") : String(localized: "\(snapshot.inPersonalRange) in your personal range"))
                        .font(StrandFont.overline).foregroundStyle(StrandPalette.textSecondary).fixedSize(horizontal: false, vertical: true)
                }
            }
        }.buttonStyle(.plain).foregroundStyle(StrandPalette.textPrimary)
    }

    private func stressMonitor(_ snapshot: PerformanceSnapshot) -> some View {
        let matchesStressKey = stressKey == "\(repo.deviceId)|\(day)"
        let hours = (day == today && matchesStressKey) ? stressTimeline : []
        let series = (day == today && matchesStressKey) ? stressSeries : nil
        // Header = the last point actually drawn, so its value, label and colour match the curve.
        let latest = series?.points.last?.level ?? hours.last(where: \.hasData)?.level
        let value = latest ?? snapshot.stress
        return NavigationLink(value: TabRoute.stress) {
            PerformancePanel {
                VStack(alignment: .leading, spacing: NoopMetrics.space2) {
                    Label("Stress estimate", systemImage: "waveform.path.ecg").font(StrandFont.overline)
                    if let value {
                        HStack {
                            Text(PerformanceFormat.number(value, decimals: 1)).font(StrandFont.title2)
                            Text(StressBand(score: value).title).font(StrandFont.footnote)
                        }
                        .foregroundStyle(StressBand(score: value).tint)
                        Text(latest != nil ? String(localized: "Latest hourly estimate") : String(localized: "Daily proxy, 0–3"))
                            .font(StrandFont.footnote).foregroundStyle(StrandPalette.textSecondary)
                    }
                    if let series, !series.isEmpty {
                        DayStressChart(series: series).equatable()
                        let low = PerformanceFormat.duration(Double(series.lowMinutes))
                        let medium = PerformanceFormat.duration(Double(series.mediumMinutes))
                        let high = PerformanceFormat.duration(Double(series.highMinutes))
                        Text("Low \(low) · Medium \(medium) · High \(high)")
                            .font(StrandFont.footnote).monospacedDigit().foregroundStyle(StrandPalette.textSecondary)
                            .lineLimit(2).minimumScaleFactor(0.8).fixedSize(horizontal: false, vertical: true)
                        Text("NROOP estimate from your heart rate and HRV. The band is your sleep, excluded from the Low / Medium / High totals.")
                            .font(StrandFont.overline).foregroundStyle(StrandPalette.textTertiary)
                            .fixedSize(horizontal: false, vertical: true)
                    } else if day != today {
                        Text("Hourly stress is shown for today.")
                            .font(StrandFont.footnote).foregroundStyle(StrandPalette.textSecondary)
                    } else if stressLoaded {
                        Text("No hourly stress measurements available.")
                            .font(StrandFont.footnote).foregroundStyle(StrandPalette.textSecondary)
                    } else {
                        ProgressView()
                    }
                }
            }
        }.buttonStyle(.plain).foregroundStyle(StrandPalette.textPrimary)
    }

    @ViewBuilder private func pillarContents(_ snapshot: PerformanceSnapshot) -> some View {
        if context.domain == .sleep {
            PerformancePanel {
                VStack(spacing: 0) {
                    measure("sleep_performance", snapshot)
                    Divider()
                    measure("sleep_total_min", snapshot, fallback: snapshot.daily?.totalSleepMin)
                    Divider()
                    measure("hours_vs_needed_pct", snapshot)
                    Divider()
                    measure("sleep_consistency", snapshot)
                    Divider()
                    measure("sleep_efficiency", snapshot, fallback: snapshot.daily?.efficiency.map { $0 <= 1 ? $0 * 100 : $0 })
                    Divider()
                    measure("sleep_need_min", snapshot)
                    Divider()
                    measure("sleep_debt_min", snapshot)
                }
            }
            sleepDetail(snapshot)
            nightStress(snapshot)
            sleepWeek(snapshot)
            PerformanceFullHistoryLink(key: context.domain.metricKey)
            PerformanceCoachLink(context: context)
            Button { showManualSleep = true } label: {
                Label("Add sleep", systemImage: "plus.circle")
                    .foregroundStyle(PerformanceDesign.sleep)
            }
            .sheet(isPresented: $showManualSleep) {
                ManualSleepEntry(end: min(Int(Date().timeIntervalSince1970),
                    Int((PerformanceSnapshotModel.localNoon(day) ?? Date()).timeIntervalSince1970)))
            }
            trendLink("sleep_total_min")
            trendLink("sleep_consistency")
            NavigationLink { SleepClockStressLabView(repo: repo).modifier(PerformanceLegacyContextReset()) } label: {
                Label("Experimental sleep stress research", systemImage: "waveform.path.ecg").font(StrandFont.subhead)
            }
            Text("Night activation is an unvalidated local research proxy, not an official WHOOP sleep stress score.")
                .font(StrandFont.footnote).foregroundStyle(StrandPalette.textSecondary)
            NavigationLink(value: TabRoute.sleep) { Label("Detailed sleep tools", systemImage: "moon.zzz").font(StrandFont.subhead) }
        } else if context.domain == .recovery {
            Text(day == today ? String(localized: "Today vs. last 30 days") : String(localized: "Selected day vs. previous 30 days"))
                .font(StrandFont.footnote).foregroundStyle(StrandPalette.textSecondary)
            PerformancePanel {
                VStack(spacing: 0) {
                    measure("hrv", snapshot, fallback: snapshot.daily?.avgHrv)
                    Divider()
                    measure("rhr", snapshot, fallback: snapshot.daily?.restingHr.map(Double.init))
                    Divider()
                    measure("resp_rate", snapshot, fallback: snapshot.daily?.respRateBpm)
                    Divider()
                    measure("sleep_performance", snapshot)
                }
            }
            if let insight = recoveryInsight(snapshot) {
                PerformancePanel {
                    Label(insight, systemImage: "text.bubble").font(StrandFont.subhead)
                        .foregroundStyle(StrandPalette.textSecondary).fixedSize(horizontal: false, vertical: true)
                }
            }
            recoveryBars(snapshot)
            weekChart(String(localized: "HRV · 7 days"), key: "hrv", snapshot: snapshot, color: PerformanceDesign.recoveryHigh, bars: false)
            weekChart(String(localized: "Resting heart rate · 7 days"), key: "rhr", snapshot: snapshot, color: PerformanceDesign.recoveryLow, bars: false)
            weekChart(String(localized: "Respiratory rate · 7 days"), key: "resp_rate", snapshot: snapshot, color: PerformanceDesign.recoveryHigh, bars: false)
            weekChart(String(localized: "Sleep performance · 7 days"), key: "sleep_performance", snapshot: snapshot, color: PerformanceDesign.sleep, bars: true)
            PerformanceFullHistoryLink(key: context.domain.metricKey)
            PerformanceCoachLink(context: context)
            Text("These measurements provide context; they are not a percentage breakdown of the recovery score.")
                .font(StrandFont.footnote).foregroundStyle(StrandPalette.textSecondary)
            trendLink("hrv")
            trendLink("rhr")
        } else {
            if day == today { effortTarget(snapshot) }
            Text(day == today ? String(localized: "Today vs. last 30 days") : String(localized: "Selected day vs. previous 30 days"))
                .font(StrandFont.footnote).foregroundStyle(StrandPalette.textSecondary)
            PerformancePanel {
                VStack(spacing: 0) {
                    measure("hr_zones13_min", snapshot)
                    Divider()
                    measure("hr_zones45_min", snapshot)
                    Divider()
                    measure("strength_min", snapshot)
                    Divider()
                    measure(snapshot.value("steps") != nil ? "steps" : "steps_est", snapshot)
                }
            }
            weekChart(String(localized: "Effort · 7 days"), key: "strain", snapshot: snapshot, color: PerformanceDesign.effort, bars: true)
            zonesWeekChart(snapshot)
            weekChart(String(localized: "Steps · 7 days"), key: (snapshot.series["steps"] ?? []).isEmpty ? "steps_est" : "steps",
                      snapshot: snapshot, color: PerformanceDesign.effort, bars: true)
            PerformanceFullHistoryLink(key: context.domain.metricKey)
            PerformanceCoachLink(context: context)
            activityList(snapshot, includeSleep: false)
            trendLink("strain")
            if day == today { WorkoutStartControl() }
        }
    }

    /// Real points of the visible 7-day window only (missing days stay empty).
    private struct WeekPoint: Identifiable {
        let date: Date
        let value: Double
        var id: Date { date }
    }

    private func weekPoints(_ snapshot: PerformanceSnapshot, key: String) -> [WeekPoint] {
        (snapshot.series[key] ?? []).compactMap { point -> WeekPoint? in
            guard context.contains(point.day), point.value.isFinite,
                  let date = PerformanceSnapshotModel.localNoon(point.day) else { return nil }
            return WeekPoint(date: date, value: key == "strain"
                ? UnitFormatter.effortValue(point.value, scale: PerformanceFormat.effortScale) : point.value)
        }
    }

    @ViewBuilder private func weekChart(_ title: String, key: String, snapshot: PerformanceSnapshot, color: Color, bars: Bool) -> some View {
        let points = weekPoints(snapshot, key: key)
        if !points.isEmpty {
            NavigationLink(value: TabRoute.performance(PerformanceContext(day: day, domain: .trend, metric: key)!)) {
                PerformancePanel {
                    VStack(alignment: .leading, spacing: NoopMetrics.space2) {
                        HStack {
                            Text(title).font(StrandFont.headline)
                            Spacer()
                            Image(systemName: "chevron.right").font(StrandFont.footnote).foregroundStyle(StrandPalette.textSecondary)
                        }
                        Chart(points) { point in
                            if bars {
                                BarMark(x: .value("Day", point.date, unit: .day), y: .value(title, point.value))
                                    .foregroundStyle(color)
                            } else {
                                LineMark(x: .value("Day", point.date, unit: .day), y: .value(title, point.value))
                                    .foregroundStyle(color)
                                    .lineStyle(StrokeStyle(lineWidth: PerformanceDesign.chartStroke))
                                PointMark(x: .value("Day", point.date, unit: .day), y: .value(title, point.value))
                                    .foregroundStyle(color)
                            }
                        }
                        .chartXAxis { AxisMarks(values: .stride(by: .day)) { _ in AxisValueLabel(format: .dateTime.weekday(.narrow)) } }
                        .chartYScale(domain: .automatic(includesZero: bars))
                        .frame(height: PerformanceDesign.compactChartHeight)
                    }
                }
            }.buttonStyle(.plain).foregroundStyle(StrandPalette.textPrimary)
        }
    }

    private struct ZoneBar: Identifiable {
        let date: Date
        let band: String
        let minutes: Double
        var id: String { band + String(date.timeIntervalSince1970) }
    }

    @ViewBuilder private func zonesWeekChart(_ snapshot: PerformanceSnapshot) -> some View {
        let low = String(localized: "Zones 1–3")
        let high = String(localized: "Zones 4–5")
        let bars = weekPoints(snapshot, key: "hr_zones13_min").map { ZoneBar(date: $0.date, band: low, minutes: $0.value) }
            + weekPoints(snapshot, key: "hr_zones45_min").map { ZoneBar(date: $0.date, band: high, minutes: $0.value) }
        if !bars.isEmpty {
            let totalMinutes = bars.reduce(0) { $0 + $1.minutes }
            NavigationLink(value: TabRoute.performance(PerformanceContext(day: day, domain: .trend, metric: "hr_zones13_min")!)) {
                PerformancePanel {
                    VStack(alignment: .leading, spacing: NoopMetrics.space2) {
                        HStack {
                            Text("Heart rate zones · 7 days").font(StrandFont.headline)
                            Spacer()
                            if totalMinutes > 0 {
                                Text(PerformanceFormat.duration(totalMinutes)).font(StrandFont.subhead).monospacedDigit()
                                    .foregroundStyle(StrandPalette.textSecondary)
                            }
                            Image(systemName: "chevron.right").font(StrandFont.footnote).foregroundStyle(StrandPalette.textSecondary)
                        }
                        Chart(bars) { bar in
                            BarMark(x: .value("Day", bar.date, unit: .day), y: .value("Minutes", bar.minutes))
                                .foregroundStyle(by: .value("Zones", bar.band))
                        }
                        .chartForegroundStyleScale([low: PerformanceDesign.recoveryHigh, high: PerformanceDesign.recoveryMedium])
                        .chartXAxis { AxisMarks(values: .stride(by: .day)) { _ in AxisValueLabel(format: .dateTime.weekday(.narrow)) } }
                        .frame(height: PerformanceDesign.compactChartHeight)
                        Text("Minutes per day, from your strap's heart rate.")
                            .font(StrandFont.footnote).foregroundStyle(StrandPalette.textSecondary)
                    }
                }
            }.buttonStyle(.plain).foregroundStyle(StrandPalette.textPrimary)
        }
    }

    private func recoveryBars(_ snapshot: PerformanceSnapshot) -> some View {
        let points = snapshot.series["recovery"] ?? []
        let avg = PerformanceContext.mean(points.map { Optional($0.value) })
        return NavigationLink(value: TabRoute.performance(PerformanceContext(day: day, domain: .trend, metric: "recovery")!)) {
            PerformancePanel {
                VStack(alignment: .leading, spacing: NoopMetrics.space2) {
                    HStack {
                        Text("Recovery · 7 days").font(StrandFont.headline)
                        Spacer()
                        if let avg {
                            Text(PerformanceFormat.value("recovery", avg)).font(StrandFont.subhead).monospacedDigit()
                                .foregroundStyle(PerformanceContext.Domain.recovery.tint(score: avg))
                        }
                        Image(systemName: "chevron.right").font(StrandFont.footnote).foregroundStyle(StrandPalette.textSecondary)
                    }
                    if points.isEmpty {
                        Text("No recovery measurements in this period.").font(StrandFont.footnote).foregroundStyle(StrandPalette.textSecondary)
                    } else {
                        Chart(points, id: \.day) { point in
                            if let date = PerformanceSnapshotModel.localNoon(point.day) {
                                BarMark(x: .value("Day", date, unit: .day), y: .value("Recovery", point.value))
                                    .foregroundStyle(PerformanceContext.Domain.recovery.tint(score: point.value))
                            }
                        }
                        .chartXAxis { AxisMarks(values: .stride(by: .day)) { _ in AxisValueLabel(format: .dateTime.weekday(.narrow)) } }
                        .chartYScale(domain: 0...100)
                        .frame(height: PerformanceDesign.compactChartHeight)
                    }
                }
            }
        }.buttonStyle(.plain).foregroundStyle(StrandPalette.textPrimary)
    }

    private func measure(_ key: String, _ snapshot: PerformanceSnapshot, fallback: Double? = nil) -> some View {
        let metric = PerformanceFormat.metric(key)
        let value = snapshot.value(key) ?? PerformanceContext.finite(fallback)
        let baseline = snapshot.baselines[key] ?? ownAverages[key]
        let bandKeys: Set<String> = ["sleep_performance", "hours_vs_needed_pct", "sleep_consistency", "sleep_efficiency"]
        let change = Self.direction(value, baseline)
        var favorable: Bool? = nil
        if context.domain == .recovery || context.domain == .effort, change != 0, let better = metric?.higherIsBetter {
            favorable = (change > 0) == better
        }
        return NavigationLink(value: TabRoute.performance(PerformanceContext(day: day, domain: .trend, metric: key)!)) {
            PerformanceMeasureRow(title: PerformanceFormat.title(key), value: PerformanceFormat.value(key, value),
                                  caption: value == nil ? String(localized: "Measurement unavailable") : sourceCaption(snapshot.source(key)),
                                  symbol: metric?.icon ?? "waveform.path.ecg",
                                  baseline: baseline.map { String(localized: "30-day avg \(PerformanceFormat.value(key, $0))") },
                                  direction: change,
                                  favorable: favorable,
                                  badge: bandKeys.contains(key) ? PerformanceBand(percent: value) : nil)
        }.buttonStyle(.plain)
    }

    /// +1 / -1 when today differs from the 30-day average by more than 3 %, else 0.
    static func direction(_ value: Double?, _ baseline: Double?) -> Int {
        guard let value, let baseline, value.isFinite, baseline.isFinite, baseline != 0 else { return 0 }
        let change = (value - baseline) / abs(baseline)
        return change > 0.03 ? 1 : change < -0.03 ? -1 : 0
    }

    /// Short, factual recovery comment from today's HRV / RHR against their own 30-day average.
    private func recoveryInsight(_ snapshot: PerformanceSnapshot) -> String? {
        var parts: [String] = []
        if let hrv = snapshot.value("hrv") ?? PerformanceContext.finite(snapshot.daily?.avgHrv),
           let base = snapshot.baselines["hrv"], base > 0 {
            let pct = Int(((hrv - base) / base * 100).rounded())
            let pctText = "\(abs(pct)) %"
            if pct > 0 { parts.append(String(localized: "Your HRV is \(pctText) above your 30-day average.")) }
            else if pct < 0 { parts.append(String(localized: "Your HRV is \(pctText) below your 30-day average.")) }
            else { parts.append(String(localized: "Your HRV matches your 30-day average.")) }
        }
        if let rhr = snapshot.value("rhr") ?? snapshot.daily?.restingHr.map(Double.init),
           let base = snapshot.baselines["rhr"], base > 0 {
            let diff = Int((rhr - base).rounded())
            if diff > 0 { parts.append(String(localized: "Resting heart rate is \(diff) bpm above your 30-day average.")) }
            else if diff < 0 { parts.append(String(localized: "Resting heart rate is \(-diff) bpm below your 30-day average.")) }
            else { parts.append(String(localized: "Resting heart rate matches your 30-day average.")) }
        }
        return parts.isEmpty ? nil : parts.joined(separator: " ")
    }

    /// Adjustable daily Effort target (0–21), defaulting to NROOP's suggestion from today's recovery.
    @ViewBuilder private func effortTarget(_ snapshot: PerformanceSnapshot) -> some View {
        let recovery = snapshot.value("recovery")
        let suggested = NroopEffortTarget.suggested(recovery: recovery)
        if PerformanceFormat.effortScale == .whoop,
           let target = NroopEffortTarget.value(day: day, raw: effortTargetsRaw, recovery: recovery) {
            let current = displayedScore(.effort, snapshot).map { UnitFormatter.effortValue($0, scale: .whoop) }
            let customised = NroopEffortTarget.parse(effortTargetsRaw)[day] != nil
            PerformancePanel {
                VStack(alignment: .leading, spacing: NoopMetrics.space2) {
                    HStack {
                        Label("Daily Effort target", systemImage: "scope").font(StrandFont.headline)
                        Spacer()
                        if let current {
                            Text(effortStatusTitle(current: current, target: target)).font(StrandFont.subhead)
                                .foregroundStyle(effortStatusColor(current: current, target: target))
                        }
                    }
                    Stepper(value: Binding(get: { target },
                                           set: { effortTargetsRaw = NroopEffortTarget.setting($0, day: day, in: effortTargetsRaw) }),
                            in: NroopEffortTarget.range, step: 0.5) {
                        Text("Target \(String(format: "%.1f", target)) / 21").font(StrandFont.title2).monospacedDigit()
                            .foregroundStyle(PerformanceDesign.effort)
                    }
                    if let current {
                        ProgressView(value: min(current, 21), total: 21)
                            .tint(effortStatusColor(current: current, target: target))
                        let remaining = String(format: "%.1f", max(0, target - current))
                        Text("Remaining to reach your target: \(remaining)")
                            .font(StrandFont.subhead).foregroundStyle(StrandPalette.textSecondary)
                    }
                    if customised, let suggested {
                        Button("Use the suggestion (\(String(format: "%.1f", suggested)))") {
                            var values = NroopEffortTarget.parse(effortTargetsRaw)
                            values[day] = nil
                            effortTargetsRaw = NroopEffortTarget.encode(values)
                        }.font(StrandFont.subhead)
                    }
                    if let recovery {
                        let recoveryText = "\(Int(recovery.rounded())) %"
                        Text("Suggestion based on a recovery of \(recoveryText). A NROOP guide, not WHOOP's Strain Coach.")
                            .font(StrandFont.footnote).foregroundStyle(StrandPalette.textSecondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
        }
    }

    private func effortStatusTitle(current: Double, target: Double) -> String {
        switch NroopEffortTarget.status(current: current, target: target) {
        case .below: return String(localized: "Below target")
        case .inZone: return String(localized: "In the zone")
        case .above: return String(localized: "Above target")
        }
    }

    private func effortStatusColor(current: Double, target: Double) -> Color {
        switch NroopEffortTarget.status(current: current, target: target) {
        case .below: return PerformanceDesign.effort
        case .inZone: return PerformanceDesign.recoveryHigh
        case .above: return PerformanceDesign.recoveryMedium
        }
    }

    private func trendLink(_ key: String) -> some View {
        NavigationLink(value: TabRoute.performance(PerformanceContext(day: day, domain: .trend, metric: key)!)) {
            PerformancePanel { PerformanceMeasureRow(title: PerformanceFormat.title(key),
                                                     value: "", caption: String(localized: "Explore this trend"), symbol: "chart.xyaxis.line") }
        }.buttonStyle(.plain)
    }

    private struct SleepEditSelection: Identifiable {
        let session: CachedSleepSession
        var id: Int { session.startTs }
    }

    @ViewBuilder private func sleepDetail(_ snapshot: PerformanceSnapshot) -> some View {
        if let night = snapshot.night {
            HStack {
                Text(day == today ? String(localized: "Last night’s sleep") : String(localized: "My night"))
                    .font(StrandFont.title2)
                Spacer()
                if let target = night.editTarget {
                    Button { editingSleep = SleepEditSelection(session: target) } label: {
                        Label("Edit sleep times", systemImage: "pencil")
                    }
                    .font(StrandFont.subhead)
                    .foregroundStyle(PerformanceDesign.sleep)
                }
            }
            PerformancePanel {
                VStack(alignment: .leading, spacing: NoopMetrics.space3) {
                    Text("\(night.onsetText) – \(night.wakeText)").font(StrandFont.subhead)
                    if night.session.userEdited && night.session.stagesJSON == nil {
                        Text("Manual entry").font(StrandFont.footnote)
                    }
                    SleepStageTimeline(night: night, intervals: night.realSegments ?? [],
                                       heartRate: nightHRKey == nightKey(night) ? nightHeartRate : [], days: repo.days)
                }
            }
            .task(id: "\(nightKey(night))-\(repo.refreshSeq)") {
                let key = nightKey(night)
                if nightHRKey != key { nightHeartRate = []; nightStressResult = nil; nightHRKey = key }
                let readings = await repo.hrBuckets(from: night.session.effectiveStartTs,
                                                     to: night.session.endTs, bucketSeconds: 60)
                guard !Task.isCancelled, readings != nightHeartRate else { return }
                nightHeartRate = readings
                nightStressResult = NightStressEstimate.compute(readings)
            }
            .sheet(item: $editingSleep) { selection in
                let target = selection.session
                SleepTimeEditor(bedTs: target.effectiveStartTs, wakeTs: target.endTs,
                                coverage: min(target.startTs, target.effectiveStartTs)...target.endTs,
                                onSave: { start, end in
                                    await repo.editSleepTimes(detectedStartTs: target.startTs, oldEndTs: target.endTs,
                                                              storedStagesJSON: target.stagesJSON, newStartTs: start, newEndTs: end)
                                    let age = max(0, Int(Date().timeIntervalSince1970) - min(end, target.endTs)) / 86_400
                                    await intelligenceRef?.analyzeRecent(maxDays: max(21, age + 2))
                                    await repo.refresh()
                                })
            }
            ForEach(snapshot.sleepSessions.filter { !night.mainGroupStarts.contains($0.startTs) },
                    id: \.startTs) { nap in
                PerformancePanel { napMeasure(nap) }
            }
        }
    }

    private func nightKey(_ night: Night) -> String {
        "\(repo.deviceId)|\(night.session.effectiveStartTs)-\(night.session.endTs)"
    }

    /// NROOP night stress estimate from the night HR already loaded for the sleep chart (no extra read). Shown
    /// only for the night it was computed from: a day without a night has no sleep stress.
    @ViewBuilder private func nightStress(_ snapshot: PerformanceSnapshot) -> some View {
        if let night = snapshot.night, nightHRKey == nightKey(night), let result = nightStressResult {
            PerformancePanel {
                VStack(alignment: .leading, spacing: NoopMetrics.space3) {
                    Label("Sleep stress", systemImage: "waveform.path.ecg").font(StrandFont.headline)
                    Chart(result.points, id: \.ts) { point in
                        LineMark(x: .value("Time", Date(timeIntervalSince1970: TimeInterval(point.ts))),
                                 y: .value("Stress", point.level))
                        .interpolationMethod(.monotone)
                        .foregroundStyle(StressRamp.calm)
                        .lineStyle(StrokeStyle(lineWidth: PerformanceDesign.chartStroke))
                    }
                    .chartYScale(domain: 0...3)
                    .chartYAxis { AxisMarks(position: .leading, values: [0.0, 1.0, 2.0, 3.0]) }
                    .frame(height: PerformanceDesign.compactChartHeight)
                    HStack {
                        stressBandDuration(String(localized: "High stress level"), minutes: result.highMinutes, color: StressRamp.color(2.5))
                        stressBandDuration(String(localized: "Medium stress level"), minutes: result.mediumMinutes, color: StressRamp.color(1.5))
                        stressBandDuration(String(localized: "Low stress level"), minutes: result.lowMinutes, color: StressRamp.color(0.5))
                    }
                    let floorText = "\(Int(result.floorBpm.rounded())) bpm"
                    Text("NROOP estimate: how far your heart rate rises above its calmest level of the night (\(floorText)). Not WHOOP's Sleep Stress score.")
                        .font(StrandFont.footnote).foregroundStyle(StrandPalette.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }

    private func stressBandDuration(_ title: String, minutes: Int, color: Color) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 4) { Circle().fill(color).frame(width: 8, height: 8); Text(title).font(StrandFont.footnote) }
            Text(PerformanceFormat.duration(Double(minutes))).font(StrandFont.subhead).monospacedDigit()
        }.frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder private func sleepWeek(_ snapshot: PerformanceSnapshot) -> some View {
        let previous = snapshot.sleepWeek.dropLast().last.map { Repository.localDayKey($0.date) }
        let recentEffort = snapshot.series["strain"]?.first { $0.day == previous }?.value
        PerformancePanel {
            HoursVsNeededCard(slept: snapshot.value("sleep_total_min"), needed: snapshot.value("sleep_need_min"),
                              debt: snapshot.value("sleep_debt_min"),
                              recentEffort: recentEffort.map { PerformanceFormat.effort($0) })
        }
        PerformancePanel {
            ConsistencyCard(week: snapshot.sleepWeek, score: snapshot.value("sleep_consistency"))
        }
        if !snapshot.sleepWeek.isEmpty {
            PerformancePanel {
                VStack(alignment: .leading, spacing: NoopMetrics.space3) {
                    Text("Weekly sleep performance").font(StrandFont.headline)
                    HStack(alignment: .bottom, spacing: NoopMetrics.space1) {
                        ForEach(snapshot.sleepWeek) { night in
                            let key = Repository.localDayKey(night.date)
                            let score = snapshot.series["sleep_performance"]?.first { $0.day == key }?.value
                            sleepPerformanceBar(night.date, score: score)
                        }
                    }
                }
            }
        }
    }

    private func sleepPerformanceBar(_ date: Date, score: Double?) -> some View {
        let weekday = date.formatted(.dateTime.weekday(.abbreviated).locale(AppClock.activeLocale))
        let value = score.map { ($0 / 100).formatted(.percent.precision(.fractionLength(0))) }
        return VStack(spacing: NoopMetrics.space1) {
            Text(value ?? "—").font(StrandFont.footnote).lineLimit(1).minimumScaleFactor(0.7)
            GeometryReader { geometry in
                if let score {
                    Capsule().fill(StrandPalette.surfaceInset)
                        .overlay(alignment: .bottom) {
                            Capsule().fill(PerformanceDesign.sleep)
                                .frame(height: geometry.size.height * CGFloat(min(100, max(0, score))) / 100)
                        }
                }
            }
            .frame(width: NoopMetrics.space3, height: PerformanceDesign.stageChartHeight)
            Text(weekday).font(StrandFont.footnote).lineLimit(1)
        }
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(date.formatted(.dateTime.weekday(.wide).locale(AppClock.activeLocale)))
        .accessibilityValue(value ?? String(localized: "No measurement"))
    }

    private func napMeasure(_ nap: CachedSleepSession) -> some View {
        let window = "\(PerformanceFormat.clock(nap.effectiveStartTs)) – \(PerformanceFormat.clock(nap.endTs))"
        let caption = nap.userEdited && nap.stagesJSON == nil
            ? [window, String(localized: "Manual entry")].joined(separator: " · ") : window
        return PerformanceMeasureRow(title: String(localized: "Nap"),
                                     value: PerformanceFormat.duration(SleepView.creditedMinutes(nap)),
                                     caption: caption, symbol: "powersleep")
    }

    private struct TimelineSpan: Identifiable, Equatable {
        enum Kind: Equatable { case sleep, workout, detected }
        let start: Date
        let end: Date
        let kind: Kind
        let symbol: String
        var id: String { "\(kind)-\(start.timeIntervalSince1970)" }
    }

    private struct TimelinePoint: Identifiable, Equatable {
        let date: Date
        let bpm: Double
        var id: Date { date }
    }

    /// Equatable wrapper around the "My day" HR chart so unrelated Home updates don't re-layout up to 288 LineMarks.
    private struct DayHeartRateChart: View, Equatable {
        let points: [TimelinePoint]
        let spans: [TimelineSpan]
        let first: Date
        let lastDate: Date
        let floorY: Double
        let top: Double

        private func spanColor(_ kind: TimelineSpan.Kind) -> Color {
            switch kind {
            case .sleep: return PerformanceActivityStyle.sleepPill
            case .workout: return PerformanceActivityStyle.workoutPill
            case .detected: return PerformanceDesign.recoveryMedium
            }
        }

        var body: some View {
            Chart {
                ForEach(spans) { span in
                    let bandStart = max(span.start, first)
                    let bandEnd = min(span.end, lastDate)
                    if bandEnd > bandStart {
                        RectangleMark(xStart: .value("Start", bandStart), xEnd: .value("End", bandEnd),
                                      yStart: .value("Low", floorY), yEnd: .value("High", top))
                            .foregroundStyle(spanColor(span.kind).opacity(span.kind == .detected ? 0.10 : 0.16))
                        PointMark(x: .value("Middle", Date(timeIntervalSince1970: (bandStart.timeIntervalSince1970
                                                                                   + bandEnd.timeIntervalSince1970) / 2)),
                                  y: .value("Icon", top))
                            .symbolSize(0)
                            .annotation(position: .overlay) {
                                Image(systemName: span.symbol).font(.system(size: 12, weight: .semibold))
                                    .foregroundStyle(spanColor(span.kind))
                            }
                    }
                }
                ForEach(points) { point in
                    LineMark(x: .value("Time", point.date), y: .value("BPM", point.bpm))
                        .foregroundStyle(PerformanceDesign.recoveryHigh.opacity(0.85))
                        .lineStyle(StrokeStyle(lineWidth: 1.4))
                        .interpolationMethod(.monotone)
                }
            }
            .chartYScale(domain: floorY...(top + 8))
            .chartXAxis { AxisMarks(values: .stride(by: .hour, count: 6)) { _ in
                AxisGridLine(); AxisValueLabel(format: .dateTime.hour()) } }
            .frame(height: PerformanceDesign.compactChartHeight + 20)
        }
    }

    /// Sleep and recorded workouts of the day, plus NROOP-detected bouts: at least 10 minutes (two
    /// consecutive 5-minute buckets) at or above the Zone 2 floor that overlap nothing already recorded.
    private func timelineSpans(_ snapshot: PerformanceSnapshot) -> [TimelineSpan] {
        var spans: [TimelineSpan] = []
        if let night = snapshot.night {
            spans.append(TimelineSpan(start: Date(timeIntervalSince1970: TimeInterval(night.session.effectiveStartTs)),
                                      end: Date(timeIntervalSince1970: TimeInterval(night.session.endTs)), kind: .sleep, symbol: "moon.fill"))
        }
        for nap in snapshot.sleepSessions where !(snapshot.night?.mainGroupStarts.contains(nap.startTs) ?? false) {
            spans.append(TimelineSpan(start: Date(timeIntervalSince1970: TimeInterval(nap.effectiveStartTs)),
                                      end: Date(timeIntervalSince1970: TimeInterval(nap.endTs)), kind: .sleep, symbol: "moon.fill"))
        }
        for row in snapshot.workouts {
            spans.append(TimelineSpan(start: Date(timeIntervalSince1970: TimeInterval(row.startTs)),
                                      end: Date(timeIntervalSince1970: TimeInterval(row.endTs)), kind: .workout, symbol: sportSymbol(row.sport)))
        }
        guard let zone2 = profile.hrZoneSet.zones.first(where: { $0.number == 2 })?.lower, zone2 > 0 else { return spans }
        let recorded = spans
        var runStart: Int?
        var last = 0
        var count = 0
        func close() {
            if let first = runStart, count >= 2 {
                let span = TimelineSpan(start: Date(timeIntervalSince1970: TimeInterval(first)),
                                        end: Date(timeIntervalSince1970: TimeInterval(last + 300)), kind: .detected, symbol: "figure.walk")
                if !recorded.contains(where: { $0.start < span.end && span.start < $0.end }) { spans.append(span) }
            }
            runStart = nil; count = 0
        }
        for bucket in dayHeartRate {
            let elevated = bucket.bpm.isFinite && bucket.bpm >= zone2
            if elevated, runStart != nil, bucket.ts - last <= 300 { last = bucket.ts; count += 1 }
            else if elevated { close(); runStart = bucket.ts; last = bucket.ts; count = 1 }
            else { close() }
        }
        close()
        return spans
    }

    @ViewBuilder private func dayTimeline(_ snapshot: PerformanceSnapshot) -> some View {
        let points = dayHRKey == "\(repo.deviceId)|\(day)|\(context.domain.rawValue)" ? dayPoints : []
        if points.count >= 6, let first = points.first?.date, let lastDate = points.last?.date {
            let spans = daySpans.filter { $0.end > first && $0.start < lastDate }
            let top = (points.map(\.bpm).max() ?? 150) + 18
            let floorY = max(0, (points.map(\.bpm).min() ?? 40) - 10)
            let detected = spans.filter { $0.kind == .detected }
            PerformancePanel {
                VStack(alignment: .leading, spacing: NoopMetrics.space2) {
                    HStack {
                        Text("My day").font(StrandFont.headline)
                        Spacer()
                        Text("Heart rate").font(StrandFont.footnote).foregroundStyle(StrandPalette.textSecondary)
                    }
                    DayHeartRateChart(points: points, spans: spans, first: first, lastDate: lastDate, floorY: floorY, top: top).equatable()
                    if let night = snapshot.night {
                        // Exact detected times, so the band can be checked against the heart-rate trace.
                        let onset = PerformanceFormat.clock(night.session.effectiveStartTs)
                        let wake = PerformanceFormat.clock(night.session.endTs)
                        Label(String(localized: "Detected night \(onset) – \(wake)"), systemImage: "moon.fill")
                            .font(StrandFont.footnote).foregroundStyle(StrandPalette.textSecondary)
                        // A recorded block before the sleep onset (awake in bed) is not part of the night band.
                        if let span = SleepView.mainNightSpan(snapshot.sleepSessions, habitualMidsleepSec: night.habitualMidsleepSec),
                           span.start < night.session.effectiveStartTs - 300 {
                            Text(String(localized: "Recording started at \(PerformanceFormat.clock(span.start)); sleep onset detected later."))
                                .font(StrandFont.overline).foregroundStyle(StrandPalette.textTertiary)
                        }
                    }
                    ForEach(detected) { span in
                        let window = "\(PerformanceFormat.clock(Int(span.start.timeIntervalSince1970))) – \(PerformanceFormat.clock(Int(span.end.timeIntervalSince1970)))"
                        Label(String(localized: "Possible activity \(window) · NROOP detection"), systemImage: "figure.walk")
                            .font(StrandFont.footnote).foregroundStyle(StrandPalette.textSecondary)
                    }
                    if !detected.isEmpty {
                        Button { showManualWorkout = true } label: {
                            Label("Add activity", systemImage: "plus").font(StrandFont.subhead)
                        }
                    }
                    Text("Bands show your recorded sleep and activities. Yellow periods are sustained heart rate at Zone 2 or above for 10 minutes or more, detected by NROOP from your strap.")
                        .font(StrandFont.overline).foregroundStyle(StrandPalette.textTertiary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }

    private func spanColor(_ kind: TimelineSpan.Kind) -> Color {
        switch kind {
        case .sleep: return PerformanceActivityStyle.sleepPill
        case .workout: return PerformanceActivityStyle.workoutPill
        case .detected: return PerformanceDesign.recoveryMedium
        }
    }

    /// "7:48" style duration for the activity pill (real minutes only).
    static func clockDuration(_ minutes: Double?) -> String {
        guard let minutes, minutes.isFinite, minutes > 0 else { return "—" }
        let total = Int(minutes.rounded())
        return String(format: "%d:%02d", total / 60, total % 60)
    }

    private func creditedSleep(_ night: Night) -> Double? {
        let minutes = SleepView.creditedMinutes(night.session)
        return minutes > 0 ? minutes : nil
    }

    private func activityList(_ snapshot: PerformanceSnapshot, includeSleep: Bool, showTodayControls: Bool = true) -> some View {
        let mainStarts = snapshot.night?.mainGroupStarts ?? []
        let naps = includeSleep ? snapshot.sleepSessions.filter { !mainStarts.contains($0.startTs) } : []
        return VStack(alignment: .leading, spacing: NoopMetrics.space2) {
            HStack {
                Text(day == today ? String(localized: "Today’s Activities") : String(localized: "Activities"))
                    .font(StrandFont.overline).tracking(PerformanceDesign.labelTracking).textCase(.uppercase)
                    .foregroundStyle(StrandPalette.textSecondary)
                Spacer()
                NavigationLink(value: TabRoute.workouts) {
                    Image(systemName: "arrow.up.left.and.arrow.down.right").font(StrandFont.footnote)
                        .foregroundStyle(StrandPalette.textSecondary)
                        .frame(width: PerformanceDesign.controlDiameter, height: 28)
                }.accessibilityLabel("All activities")
            }
            if includeSleep, let night = snapshot.night {
                NavigationLink(value: TabRoute.performance(PerformanceContext(day: day, domain: .sleep)!)) {
                    PerformanceActivityCard(badge: Self.clockDuration(night.stages.asleep > 0
                                                ? night.stages.asleep : creditedSleep(night)),
                                            badgeColor: PerformanceActivityStyle.sleepPill, symbol: "moon.fill",
                                            title: String(localized: "Sleep"),
                                            start: night.onsetText, end: night.wakeText)
                }.buttonStyle(.plain)
            }
            ForEach(naps, id: \.startTs) { nap in
                NavigationLink(value: TabRoute.performance(PerformanceContext(day: day, domain: .sleep)!)) {
                    PerformanceActivityCard(badge: Self.clockDuration(SleepView.creditedMinutes(nap)),
                                            badgeColor: PerformanceActivityStyle.sleepPill, symbol: "powersleep",
                                            title: String(localized: "Nap"),
                                            start: PerformanceFormat.clock(nap.effectiveStartTs), end: PerformanceFormat.clock(nap.endTs))
                }.buttonStyle(.plain)
            }
            ForEach(Array(snapshot.workouts.enumerated()), id: \.offset) { _, row in
                NavigationLink(value: TabRoute.performanceWorkout(start: row.startTs, source: row.source)) {
                    PerformanceActivityCard(badge: PerformanceFormat.effort(row.strain),
                                            badgeColor: PerformanceActivityStyle.workoutPill, symbol: sportSymbol(row.sport),
                                            title: WorkoutSource.localizedSport(row.sport),
                                            start: PerformanceFormat.clock(row.startTs), end: PerformanceFormat.clock(row.endTs))
                }.buttonStyle(.plain)
            }
            if snapshot.workouts.isEmpty, naps.isEmpty, !(includeSleep && snapshot.night != nil) {
                Text("No recorded activity for this day.").font(StrandFont.subhead).foregroundStyle(StrandPalette.textSecondary)
            }
            if includeSleep && showTodayControls && day == today {
                AutoWorkoutCard()
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: NoopMetrics.space3) { addActivityButton; WorkoutStartControl(compact: true) }
                    VStack(alignment: .leading, spacing: NoopMetrics.space3) { addActivityButton; WorkoutStartControl(compact: true) }
                }
            }
        }
    }

    private var addActivityButton: some View {
        Button { showManualWorkout = true } label: {
            HStack(spacing: NoopMetrics.space1) {
                Image(systemName: "plus")
                Text("Add activity").font(StrandFont.overline).textCase(.uppercase).lineLimit(1).minimumScaleFactor(0.7)
            }
            .foregroundStyle(StrandPalette.textPrimary)
            .frame(maxWidth: .infinity, minHeight: 44)
            .background(PerformanceActivityStyle.row, in: RoundedRectangle(cornerRadius: 10))
        }.buttonStyle(.plain)
    }

    private func healthContents(_ snapshot: PerformanceSnapshot) -> some View {
        let oxygen = PerformanceHomeData.importedOxygen(snapshot.series["spo2_imported"] ?? [], on: day)
        let availableCount = snapshot.availableVitals.count + (oxygen == nil ? 0 : 1)
        return VStack(alignment: .leading, spacing: NoopMetrics.space4) {
            Text("Health").font(StrandFont.title1)
            ageSummary(snapshot)
            stressMonitor(snapshot)
            Text("Health Monitor").font(StrandFont.headline)
            PerformancePanel {
                VStack(alignment: .leading, spacing: NoopMetrics.space2) {
                    Text("\(availableCount) available measurements").font(StrandFont.headline)
                    Text(snapshot.personalVitals.isEmpty ? String(localized: "Learning your personal reference") : String(localized: "\(snapshot.inPersonalRange) in your personal range"))
                        .font(StrandFont.subhead).foregroundStyle(StrandPalette.textSecondary)
                }
            }
            PerformancePanel {
                VStack(spacing: 0) {
                    ForEach(snapshot.vitals) { vital in
                        NavigationLink(value: TabRoute.performance(PerformanceContext(day: day, domain: .trend, metric: vital.key)!)) {
                            PerformanceMeasureRow(title: vital.label,
                                                  value: vital.day == day ? (vital.formattedValue ?? "—") : "—",
                                                  caption: healthVitalCaption(vital, snapshot: snapshot),
                                                  symbol: vital.banding.basis == .personal && vital.day == day ? (vital.banding.band == .inRange ? "checkmark.circle.fill" : "exclamationmark.circle.fill") : "circle.dashed")
                        }.buttonStyle(.plain)
                        Divider()
                    }
                    NavigationLink(value: TabRoute.health) {
                        PerformanceMeasureRow(title: String(localized: "Blood O₂"),
                            value: PerformanceFormat.value("spo2", oxygen?.value),
                            caption: oxygen == nil ? String(localized: "Not available via Bluetooth") :
                                [String(localized: "Imported"), String(localized: "Not available via Bluetooth")].joined(separator: " · "),
                            symbol: "drop")
                    }.buttonStyle(.plain)
                }
            }
            PerformanceCoachLink(context: context)
            NavigationLink { LongitudinalTrendsView(repo: repo).modifier(PerformanceLegacyContextReset()) } label: { Label("Long-term trends", systemImage: "chart.line.uptrend.xyaxis").font(StrandFont.subhead) }
            NavigationLink(value: TabRoute.health) { Label("All health tools", systemImage: "heart.text.square").font(StrandFont.subhead) }
        }
    }

    private func healthVitalCaption(_ vital: BodyVitalReading, snapshot: PerformanceSnapshot) -> String {
        guard vital.day == day, vital.value != nil else { return String(localized: "Measurement unavailable") }
        if vital.key == "resp", vital.source == .noopComputed || snapshot.source("resp_rate")?.hasSuffix("-noop") == true {
            return [String(localized: "Estimate"), vital.stateCaption].joined(separator: " · ")
        }
        return vital.stateCaption
    }

    private func ageSummary(_ snapshot: PerformanceSnapshot) -> some View {
        PerformancePanel {
            VStack(alignment: .leading, spacing: NoopMetrics.space3) {
                Text("NROOP Age").font(StrandFont.headline)
                ageSphere(agePoint(snapshot, key: "fitness_age")?.value)
                Text("On-device approximations, not WHOOP scores. Pace of Aging is not available.")
                    .font(StrandFont.footnote).foregroundStyle(StrandPalette.textSecondary)
                ForEach(["fitness_age", "body_age", "vitality"], id: \.self) { key in
                    let point = agePoint(snapshot, key: key)
                    NavigationLink(value: TabRoute.performance(PerformanceContext(day: day, domain: .trend, metric: key)!)) {
                        PerformanceMeasureRow(title: PerformanceFormat.title(key), value: PerformanceFormat.value(key, point?.value),
                                              caption: point.map { PerformanceFormat.date($0.day) } ?? String(localized: "Measurement unavailable"),
                                              symbol: PerformanceFormat.metric(key)?.icon ?? "heart")
                    }.buttonStyle(.plain)
                }
            }
        }
    }

    /// Healthspan-like layout only: a glowing sphere around the stored NROOP fitness age, and its
    /// difference with the age in your profile. Nothing is shown when either value is missing.
    @ViewBuilder private func ageSphere(_ fitnessAge: Double?) -> some View {
        if let fitnessAge, fitnessAge.isFinite, fitnessAge > 0 {
            VStack(spacing: NoopMetrics.space2) {
                ZStack {
                    Circle().fill(RadialGradient(colors: [PerformanceDesign.recoveryHigh.opacity(0.55), PerformanceDesign.recoveryHigh.opacity(0.08)],
                                                 center: .center, startRadius: 4, endRadius: 80))
                    Circle().strokeBorder(PerformanceDesign.recoveryHigh.opacity(0.6), lineWidth: 1.5)
                    VStack(spacing: 0) {
                        Text(verbatim: String(format: "%.1f", fitnessAge)).font(StrandFont.display(44)).monospacedDigit()
                        Text("NROOP estimate").font(StrandFont.overline).foregroundStyle(StrandPalette.textSecondary)
                    }
                }
                .frame(width: 150, height: 150)
                if profile.age > 0 {
                    let diff = Double(profile.age) - fitnessAge
                    let diffText = String(format: "%.1f", abs(diff))
                    Text(diff >= 0 ? String(localized: "\(diffText) years below your age (\(profile.age))")
                                   : String(localized: "\(diffText) years above your age (\(profile.age))"))
                        .font(StrandFont.subhead).foregroundStyle(diff >= 0 ? PerformanceDesign.recoveryHigh : PerformanceDesign.recoveryMedium)
                }
            }
            .frame(maxWidth: .infinity)
        }
    }

    private func agePoint(_ snapshot: PerformanceSnapshot, key: String) -> ResolvedMetricPoint? {
        snapshot.series[key]?.last(where: { $0.day <= day })
    }

    private func homeMeasurements(_ snapshot: PerformanceSnapshot) -> some View {
        let temperature = UnitPrefs.resolveTemperature(system: UnitSystem(rawValue: unitPreference) ?? .metric,
                                                       override: temperaturePreference)
        let skin = snapshot.value("skin_temp_delta")
        let skinValue = skin.map { SkinTempDisplay.formatReading(.init(value: $0, kind: .deviation),
                                                                   fahrenheit: temperature == .fahrenheit) } ?? "—"
        // Apple Health respiratory samples are not necessarily nocturnal.
        let respiratorySource = snapshot.source("resp_rate")
        let respiratory = respiratorySource == Repository.appleHealthSource ? nil : snapshot.value("resp_rate")
        let respiratoryNote = respiratorySource?.hasSuffix("-noop") == true
            ? [String(localized: "Sleep"), String(localized: "Estimate")].joined(separator: " · ")
            : String(localized: "Sleep")
        let steps = stepsPoint(snapshot)
        let energy = snapshot.value("active_kcal").flatMap { $0 >= 0 ? $0 : nil }
        let vo2 = vo2Point(snapshot)
        let vo2Key = vo2?.sourceKey == "vo2max_est" ? "vo2max_est" : "vo2max"
        return VStack(alignment: .leading, spacing: NoopMetrics.space3) {
            Text("Key Metrics").font(StrandFont.headline)
            PerformancePanel {
                VStack(spacing: 0) {
                    homeMeasurementRow(title: String(localized: "Skin Temperature"), value: skinValue,
                        caption: measurementCaption(skin, note: String(localized: "vs baseline")), symbol: "thermometer",
                        route: .performance(PerformanceContext(day: day, domain: .health)!))
                    Divider()
                    homeMeasurementRow(title: String(localized: "Respiratory Rate"),
                        value: PerformanceFormat.value("resp_rate", respiratory),
                        caption: measurementCaption(respiratory, note: respiratoryNote), symbol: "lungs",
                        route: .performance(PerformanceContext(day: day, domain: .trend, metric: "resp_rate")!))
                    Divider()
                    homeMeasurementRow(title: String(localized: "VO₂ Max"), value: vo2Value(vo2?.value),
                        caption: measurementCaption(vo2?.value, note: vo2Key == "vo2max_est" ? String(localized: "Estimate") : nil,
                                                    measuredDay: vo2?.day), symbol: "figure.run", route: .health)
                    Divider()
                    homeMeasurementRow(title: String(localized: "Steps"), value: PerformanceFormat.value("steps", steps?.value),
                        caption: measurementCaption(steps?.value, note: steps?.sourceKey == "steps_est" ? String(localized: "Estimate") : nil),
                        symbol: "figure.walk", route: .metricSourced(key: "steps", source: MetricCatalog.combinedStepsSource))
                    Divider()
                    homeMeasurementRow(title: String(localized: "Active Energy"), value: PerformanceFormat.value("active_kcal", energy),
                        caption: measurementCaption(energy, note: String(localized: "Estimate")), symbol: "flame",
                        route: .performance(PerformanceContext(day: day, domain: .trend, metric: "active_kcal")!))
                }
            }
        }
    }

    private func measurementCaption(_ value: Double?, note: String? = nil, measuredDay: String? = nil) -> String {
        guard value != nil else { return String(localized: "Measurement unavailable") }
        return [note, PerformanceFormat.date(measuredDay ?? day)].compactMap { $0 }.joined(separator: " · ")
    }

    private func vo2Point(_ snapshot: PerformanceSnapshot) -> ResolvedMetricPoint? {
        let points = PerformanceHomeData.merged(snapshot.series["vo2max"] ?? [],
                                                fallback: snapshot.series["vo2max_est"] ?? [],
                                                from: "0000-01-01", through: day)
        return PerformanceHomeData.latest(points.filter { $0.value > 0 }, through: day)
    }

    private func stepsPoint(_ snapshot: PerformanceSnapshot) -> ResolvedMetricPoint? {
        PerformanceHomeData.dailySteps(measured: snapshot.series["steps"] ?? [],
                                       estimated: snapshot.series["steps_est"] ?? [], on: day)
    }

    private func vo2Value(_ value: Double?) -> String {
        guard value != nil else { return "—" }
        return PerformanceFormat.number(value, decimals: 1) + " mL/kg/min"
    }

    private func homeMeasurementRow(title: String, value: String, caption: String, symbol: String, route: TabRoute) -> some View {
        NavigationLink(value: route) {
            PerformanceMeasureRow(title: title, value: value, caption: caption, symbol: symbol)
        }.buttonStyle(.plain)
    }

    private func activitiesContents(_ snapshot: PerformanceSnapshot) -> some View {
        VStack(alignment: .leading, spacing: NoopMetrics.space4) {
            Text("Prepare your activity").font(StrandFont.title1)
            Image("NathanWhoopSensor").resizable().scaledToFit().frame(maxWidth: .infinity).frame(height: PerformanceDesign.productHeight)
                .accessibilityLabel("Your WHOOP 5.0 sensor")
            if day == today {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: NoopMetrics.space3) { addActivityButton; WorkoutStartControl(compact: true) }
                    VStack(alignment: .leading, spacing: NoopMetrics.space3) { addActivityButton; WorkoutStartControl(compact: true) }
                }
            }
            PerformanceCoachLink(context: context)
            activityList(snapshot, includeSleep: true, showTodayControls: false)
            NavigationLink { WeeklyPlanView().modifier(PerformanceLegacyContextReset()) } label: { Label("Weekly plan", systemImage: "calendar").font(StrandFont.subhead) }
            NavigationLink(value: TabRoute.workouts) { Label("Workout history", systemImage: "figure.run").font(StrandFont.subhead) }
        }
    }

    private var emptyState: some View {
        PerformancePanel { VStack(alignment: .leading, spacing: NoopMetrics.space2) {
            Label("No score for this day", systemImage: "chart.line.downtrend.xyaxis").font(StrandFont.headline)
            Text("Some measurements may still be available even when this score has not been calculated.")
                .font(StrandFont.subhead).foregroundStyle(StrandPalette.textSecondary)
        } }
    }

    private func sourceCaption(_ source: String?) -> String? {
        guard let source else { return nil }
        return source.hasSuffix("-noop") ? String(localized: "Calculated on this device") : String(localized: "Recorded measurement")
    }
}

struct PerformanceWorkoutRouteView: View {
    let start: Int
    let source: String
    @EnvironmentObject private var repo: Repository
    @State private var row: WorkoutRow?
    @State private var loaded = false
    @EnvironmentObject private var router: NavRouter
    var body: some View {
        Group {
            if let row { WorkoutDetailView(row: row, showsDone: false) }
            else if loaded { Text("This recorded activity is unavailable.").font(StrandFont.body).padding(NoopMetrics.space4) }
            else { ProgressView() }
        }.task {
            // The activity's own days first: merging the whole history to find one row is what made this slow.
            let day = Repository.localDayKey(Date(timeIntervalSince1970: TimeInterval(start)))
            let near = PerformanceSnapshotModel.workoutLookbackDays(day: day, now: Date())
            var found = await repo.workoutRows(days: near).first { $0.startTs == start && $0.source == source }
            if found == nil, near < 4000 {
                found = await repo.workoutRows(days: 4000).first { $0.startTs == start && $0.source == source }
            }
            row = found
            if let row { router.performanceContext = PerformanceContext(day: Repository.localDayKey(Date(timeIntervalSince1970: TimeInterval(row.startTs))), domain: .activities) }
            loaded = true
        }
    }
}
#endif
