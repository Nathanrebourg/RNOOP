#if os(iOS)
import SwiftUI
import Charts
import StrandDesign

/// A date-anchored trend: missing calendar days split the line instead of being interpolated.
struct PerformanceTrendView: View {
    let initialContext: PerformanceContext
    @EnvironmentObject private var repo: Repository
    @EnvironmentObject private var router: NavRouter
    @Environment(\.dismiss) private var dismiss
    @StateObject private var model = PerformanceSnapshotModel()
    @AppStorage(UnitPrefs.systemKey) private var unitPreference = UnitSystem.metric.rawValue
    @AppStorage(UnitPrefs.temperatureKey) private var temperaturePreference = ""
    @AppStorage(UnitPrefs.skinTempDisplayKey) private var skinPreference = ""
    @AppStorage(UnitPrefs.effortScaleKey) private var effortPreference = EffortScale.whoop.rawValue
    @State private var metric: String
    @State private var window: Int
    @State private var anchorDay: String
    @State private var dataRevision = 0
    init(context: PerformanceContext) {
        initialContext = context
        _window = State(initialValue: context.windowDays == 28 ? 30 : context.windowDays)
        _anchorDay = State(initialValue: context.day)
        _metric = State(initialValue: context.metric ?? "hrv")
    }
    private var context: PerformanceContext {
        PerformanceContext(day: anchorDay, domain: .trend, metric: metric, windowDays: window)!
    }
    private var shown: PerformanceSnapshot? {
        if let loaded = model.snapshot, loaded.context == context { return loaded }
        return repo.performanceSnapshotCache.cached(repo: repo, context: context)
    }
    private var key: String { context.metric ?? "hrv" }
    private var descriptor: MetricDescriptor? { PerformanceFormat.metric(key) }
    private var loadID: String { context.id + "|" + repo.deviceId + "|" + String(dataRevision) + "|" + unitPreference + temperaturePreference + skinPreference + effortPreference }

    static let metricOptions = ["sleep_performance", "recovery", "strain", "hrv", "rhr", "resp_rate", "stress",
                                "sleep_total_min", "sleep_restorative_min", "hours_vs_needed_pct", "sleep_consistency", "sleep_efficiency",
                                "steps_est", "hr_zones13_min", "hr_zones45_min", "strength_min",
                                "fitness_age", "body_age", "vitality"]
    /// WHOOP draws daily totals and scores as bars, physiology as a line.
    static let barMetrics: Set<String> = ["sleep_performance", "recovery", "strain", "sleep_total_min", "sleep_restorative_min",
                                          "hours_vs_needed_pct", "steps_est", "hr_zones13_min", "hr_zones45_min", "strength_min"]
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: NoopMetrics.space5) {
                HStack {
                    Button { dismiss() } label: { Image(systemName: "chevron.left").frame(width: PerformanceDesign.controlDiameter, height: PerformanceDesign.controlDiameter) }.accessibilityLabel("Back")
                    Spacer()
                    Text("Trends").font(StrandFont.overline)
                    Spacer()
                    PerformanceCoachSymbol().hidden()
                }
                HStack {
                    Button { movePeriod(-1) } label: {
                        Image(systemName: "chevron.left").frame(width: PerformanceDesign.controlDiameter, height: PerformanceDesign.controlDiameter)
                    }.accessibilityLabel("Previous period")
                    Spacer()
                    Text(verbatim: shortDate(context.lowerBound) + " – " + shortDate(context.day))
                        .font(StrandFont.caption).foregroundStyle(StrandPalette.textSecondary)
                        .multilineTextAlignment(.center)
                    Spacer()
                    Button { movePeriod(1) } label: {
                        Image(systemName: "chevron.right").frame(width: PerformanceDesign.controlDiameter, height: PerformanceDesign.controlDiameter)
                    }.accessibilityLabel("Next period").disabled(anchorDay >= initialContext.day)
                }
                PerformancePanel {
                    Menu {
                        ForEach(Self.metricOptions, id: \.self) { option in
                            Button(PerformanceFormat.title(option)) { metric = option }
                        }
                    } label: {
                        HStack {
                            Label(PerformanceFormat.title(key), systemImage: descriptor?.icon ?? "chart.xyaxis.line").font(StrandFont.headline)
                            Spacer()
                            Image(systemName: "chevron.up.chevron.down")
                        }
                    }
                }
                Picker("Period", selection: Binding(get: { window }, set: { value in
                    window = value
                    anchorDay = initialContext.day
                })) {
                    Text("1W").tag(7)
                    Text("1M").tag(30)
                    Text("6M").tag(180)
                }.pickerStyle(.segmented)
                if let snapshot = shown {
                    if snapshot.hadReadErrors {
                        PerformanceReadError { Task { await model.load(repo: repo, context: context) } }
                    }
                    trend(snapshot)
                } else { ProgressView("Reading your measurements…").frame(maxWidth: .infinity) }
                PerformanceFullHistoryLink(key: key)
            }
            .padding(NoopMetrics.space4)
        }
        .background(PerformanceBackground()).toolbar(.hidden, for: .navigationBar)
        .task(id: loadID) {
            router.performanceContext = context
            await model.load(repo: repo, context: context)
        }
        .onAppear { router.performanceContext = context }
        .onReceive(repo.performanceSnapshotCache.$revision) { dataRevision = $0 }
    }


    private func shortDate(_ day: String) -> String {
        guard let date = PerformanceSnapshotModel.localNoon(day) else { return day }
        return date.formatted(.dateTime.day().month(.abbreviated).year().locale(AppClock.activeLocale))
    }

    private func movePeriod(_ direction: Int) {
        let next = context.shiftedDay(by: direction * window)
        anchorDay = min(next, initialContext.day)
    }

    private func changeColor(_ change: Int) -> Color {
        let better = key == "sleep_restorative_min" ? true : descriptor?.higherIsBetter
        guard let favorable = TrendSummary.isFavorable(change: change, higherIsBetter: better) else {
            return StrandPalette.textPrimary
        }
        return favorable ? PerformanceDesign.recoveryHigh : PerformanceDesign.recoveryMedium
    }

    private func summaryText(_ summary: TrendSummary) -> String? {
        guard let average = summary.average else { return nil }
        let a = PerformanceFormat.value(key, average)
        if let range = summary.typicalRange, let position = summary.position {
            let low = PerformanceFormat.value(key, range.lowerBound)
            let high = PerformanceFormat.value(key, range.upperBound)
            switch position {
            case .above: return String(localized: "Your average over this period (\(a)) is above your typical range (\(low) – \(high)).")
            case .within: return String(localized: "Your average over this period (\(a)) is within your typical range (\(low) – \(high)).")
            case .below: return String(localized: "Your average over this period (\(a)) is below your typical range (\(low) – \(high)).")
            }
        }
        if summary.points.count >= 2, let previous = summary.previousAverage {
            let b = PerformanceFormat.value(key, previous)
            if average > previous { return String(localized: "Your average over this period (\(a)) is above the previous period (\(b)).") }
            if average < previous { return String(localized: "Your average over this period (\(a)) is below the previous period (\(b)).") }
            return String(localized: "Your average over this period (\(a)) matches the previous period (\(b)).")
        }
        return nil
    }

    @ViewBuilder private func trend(_ snapshot: PerformanceSnapshot) -> some View {
        if let summary = snapshot.trendSummary {
            let readings = summary.points
            VStack(alignment: .leading, spacing: NoopMetrics.space2) {
                Text("Average").font(StrandFont.overline).foregroundStyle(StrandPalette.textSecondary)
                Text(PerformanceFormat.value(key, summary.average)).font(StrandFont.display(PerformanceDesign.scoreSize)).minimumScaleFactor(0.6).lineLimit(1)
                if readings.count >= 2, let change = summary.changePercent {
                    let changeText = (change > 0 ? "+" : "−") + "\(abs(change)) %"
                    Label(change == 0 ? String(localized: "Same as the previous period")
                            : String(localized: "\(changeText) vs previous period"),
                          systemImage: change > 0 ? "arrow.up.right" : change < 0 ? "arrow.down.right" : "equal")
                        .font(StrandFont.subhead).foregroundStyle(changeColor(change))
                }
                if let text = summaryText(summary) {
                    Text(verbatim: text).font(StrandFont.footnote).foregroundStyle(StrandPalette.textSecondary)
                }
                Text("\(readings.count) measured days").font(StrandFont.footnote).foregroundStyle(StrandPalette.textSecondary)
            }
            if readings.isEmpty {
                PerformancePanel { Text("No measurements in this period.").font(StrandFont.body) }
            } else if let domainStart = PerformanceSnapshotModel.localNoon(context.lowerBound),
                      let domainEnd = PerformanceSnapshotModel.localNoon(context.day),
                      domainStart <= domainEnd {
                PerformanceTrendChart(summary: summary, key: key, window: window,
                                      domainStart: domainStart, domainEnd: domainEnd,
                                      effortScale: PerformanceFormat.effortScale,
                                      unitPreference: unitPreference + temperaturePreference + skinPreference)
                    .equatable()
                    .id(context.id)
                if summary.typicalRange != nil {
                    Text("Shaded band: your typical range (average ± one standard deviation over the \(summary.typicalDays) days before this period).")
                        .font(StrandFont.footnote).foregroundStyle(StrandPalette.textSecondary)
                }
                Text("Gaps represent missing measurements, not zero.").font(StrandFont.footnote).foregroundStyle(StrandPalette.textSecondary)
                PerformanceCoachLink(context: context)
                PerformancePanel {
                    LazyVStack(alignment: .leading, spacing: NoopMetrics.space3) {
                        Text("Measurements in this period").font(StrandFont.headline)
                        ForEach(readings.reversed()) { point in
                            HStack {
                                Text(PerformanceFormat.date(point.day)).font(StrandFont.caption)
                                Spacer()
                                Text(PerformanceFormat.value(key, point.value)).font(StrandFont.subhead).monospacedDigit()
                            }
                            Divider()
                        }
                    }
                }
            }
        }
    }
}

/// Owns the selection, so dragging across the chart redraws only the chart.
private struct PerformanceTrendChart: View, Equatable {
    let summary: TrendSummary
    let key: String
    let window: Int
    let domainStart: Date
    let domainEnd: Date
    let effortScale: EffortScale
    let unitPreference: String
    @State private var selectedDate: Date?

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.summary == rhs.summary && lhs.key == rhs.key && lhs.window == rhs.window
            && lhs.domainStart == rhs.domainStart && lhs.domainEnd == rhs.domainEnd
            && lhs.effortScale == rhs.effortScale && lhs.unitPreference == rhs.unitPreference
    }

    private var selected: TrendSummary.Point? {
        guard let selectedDate else { return summary.points.last }
        return summary.points.min { abs($0.date.timeIntervalSince(selectedDate)) < abs($1.date.timeIntervalSince(selectedDate)) }
    }

    private func chartValue(_ value: Double) -> Double {
        key == "strain" ? UnitFormatter.effortValue(value, scale: effortScale) : value
    }

    private func barColor(_ value: Double) -> Color {
        switch key {
        case "recovery": return PerformanceContext.Domain.recovery.tint(score: value)
        case "strain", "steps_est", "hr_zones13_min", "hr_zones45_min", "strength_min": return PerformanceDesign.effort
        default: return PerformanceDesign.sleep
        }
    }

    private func weeklyLabel(_ value: Double) -> String {
        if key.hasSuffix("_min") { return PerformanceFormat.duration(value) }
        if let unit = PerformanceFormat.metric(key)?.unit, unit == "kg" || unit == "°C" {
            return PerformanceFormat.value(key, value)
        }
        if key == "strain" { return PerformanceFormat.number(chartValue(value), decimals: effortScale == .whoop ? 1 : 0) }
        return PerformanceFormat.number(value, decimals: PerformanceFormat.metric(key)?.decimals ?? 0)
    }

    @ChartContentBuilder private var backgroundMarks: some ChartContent {
        if let range = summary.typicalRange {
            RectangleMark(xStart: .value("Start", domainStart), xEnd: .value("End", domainEnd),
                          yStart: .value("Typical low", chartValue(range.lowerBound)),
                          yEnd: .value("Typical high", chartValue(range.upperBound)))
                .foregroundStyle(StrandPalette.textPrimary.opacity(0.08))
        }
        if let average = summary.average {
            RuleMark(y: .value("Average", chartValue(average)))
                .foregroundStyle(StrandPalette.textSecondary.opacity(0.6))
                .lineStyle(StrokeStyle(lineWidth: 1, dash: [4, 4]))
        }
    }

    @ChartContentBuilder private func marks(_ point: TrendSummary.Point) -> some ChartContent {
        if PerformanceTrendView.barMetrics.contains(key) {
            if window == 7 {
                BarMark(x: .value("Day", point.date, unit: .day), y: .value("Measurement", chartValue(point.value)))
                    .foregroundStyle(barColor(point.value))
                    .annotation(position: .top, overflowResolution: .init(x: .fit(to: .chart), y: .fit(to: .chart))) {
                        Text(verbatim: weeklyLabel(point.value))
                            .font(.caption2).foregroundStyle(StrandPalette.textSecondary)
                    }
            } else {
                BarMark(x: .value("Day", point.date, unit: .day), y: .value("Measurement", chartValue(point.value)))
                    .foregroundStyle(barColor(point.value))
            }
        } else {
            LineMark(x: .value("Day", point.date), y: .value("Measurement", chartValue(point.value)),
                     series: .value("Recorded segment", String(point.segment)))
                .foregroundStyle(PerformanceDesign.sleep)
                .lineStyle(StrokeStyle(lineWidth: PerformanceDesign.chartStroke))
            if window == 7 {
                PointMark(x: .value("Day", point.date), y: .value("Measurement", chartValue(point.value)))
                    .foregroundStyle(PerformanceDesign.sleep)
                    .annotation(position: .top, overflowResolution: .init(x: .fit(to: .chart), y: .fit(to: .chart))) {
                        Text(verbatim: weeklyLabel(point.value))
                            .font(.caption2).foregroundStyle(StrandPalette.textSecondary)
                    }
            } else {
                PointMark(x: .value("Day", point.date), y: .value("Measurement", chartValue(point.value)))
                    .foregroundStyle(PerformanceDesign.sleep)
            }
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: NoopMetrics.space2) {
            Chart {
                backgroundMarks
                ForEach(summary.points) { point in marks(point) }
                if let selected {
                    RuleMark(x: .value("Selected day", selected.date)).foregroundStyle(StrandPalette.textSecondary.opacity(0.5))
                }
            }
            .chartXScale(domain: domainStart...domainEnd)
            .chartXSelection(value: $selectedDate)
            .chartYAxis { AxisMarks(position: .leading) }
            .frame(height: PerformanceDesign.chartHeight)
            .accessibilityLabel(PerformanceFormat.title(key))
            .accessibilityValue("\(summary.points.count) measured days")
            if let selected {
                HStack {
                    Text(PerformanceFormat.date(selected.day))
                    Spacer()
                    Text(PerformanceFormat.value(key, selected.value)).font(StrandFont.headline)
                }.font(StrandFont.caption).foregroundStyle(PerformanceDesign.sleep)
            }
        }
    }
}
#endif
