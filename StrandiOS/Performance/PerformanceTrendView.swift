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
                    Text("1 week").tag(7)
                    Text("1 month").tag(30)
                    Text("6 months").tag(180)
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

    static func changeColor(_ change: Int, key: String) -> Color {
        let better = key == "sleep_restorative_min" ? true : PerformanceFormat.metric(key)?.higherIsBetter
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
            let bands = MetricBands.of(key, effortScale: PerformanceFormat.effortScale)
            VStack(alignment: .leading, spacing: NoopMetrics.space2) {
                Text("Average").font(StrandFont.overline).foregroundStyle(StrandPalette.textSecondary)
                Text(PerformanceFormat.value(key, summary.average)).font(StrandFont.display(PerformanceDesign.scoreSize)).minimumScaleFactor(0.6).lineLimit(1)
                if readings.count >= 2, let change = summary.changePercent {
                    let changeText = (change > 0 ? "+" : "−") + "\(abs(change)) %"
                    Label(change == 0 ? String(localized: "Same as the previous period")
                            : String(localized: "\(changeText) vs previous period"),
                          systemImage: change > 0 ? "arrow.up.right" : change < 0 ? "arrow.down.right" : "equal")
                        .font(StrandFont.subhead).foregroundStyle(Self.changeColor(change, key: key))
                }
                if let text = summaryText(summary) {
                    Text(verbatim: text).font(StrandFont.footnote).foregroundStyle(StrandPalette.textSecondary)
                }
                Text("\(readings.count) measured days").font(StrandFont.footnote).foregroundStyle(StrandPalette.textSecondary)
            }
            if readings.isEmpty {
                PerformancePanel { Text("No measurements in this period.").font(StrandFont.body) }
            } else if let axis = TrendAxis.build(context: context) {
                PerformanceTrendChart(summary: summary, key: key, window: window, axis: axis, bands: bands,
                                      effortScale: PerformanceFormat.effortScale,
                                      unitPreference: unitPreference + temperaturePreference + skinPreference)
                    .equatable()
                    .id(context.id)
                if summary.typicalRange != nil {
                    Text("Shaded band: your typical range (average ± one standard deviation over the \(summary.typicalDays) days before this period).")
                        .font(StrandFont.footnote).foregroundStyle(StrandPalette.textSecondary)
                }
                Text("Gaps represent missing measurements, not zero.").font(StrandFont.footnote).foregroundStyle(StrandPalette.textSecondary)
                if let bands {
                    PerformanceBreakdown(bands: bands, values: readings.map(\.value), unit: descriptor?.unit == "%" ? " %" : "")
                }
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

/// How the measured days of a period spread over the metric's bands.
private struct PerformanceBreakdown: View {
    let bands: MetricBands
    let values: [Double]
    let unit: String

    var body: some View {
        let counts = bands.counts(values)
        let days = counts.reduce(0, +)
        if days > 0 {
            PerformancePanel {
                VStack(alignment: .leading, spacing: NoopMetrics.space3) {
                    Text("Breakdown (days)").font(StrandFont.headline)
                    GeometryReader { geometry in
                        let present = counts.indices.filter { counts[$0] > 0 }
                        let width = geometry.size.width - NoopMetrics.spaceHalf * CGFloat(present.count - 1)
                        HStack(spacing: NoopMetrics.spaceHalf) {
                            ForEach(present, id: \.self) { index in
                                Rectangle().fill(bands.steps[index].band.color)
                                    .frame(width: max(0, width) * CGFloat(counts[index]) / CGFloat(days))
                            }
                        }
                    }
                    .frame(height: NoopMetrics.space3)
                    .clipShape(RoundedRectangle(cornerRadius: 3, style: .continuous))
                    .accessibilityHidden(true)
                    ForEach(bands.steps.indices, id: \.self) { index in row(index, days: counts[index]) }
                }
            }
        }
    }

    private func row(_ index: Int, days: Int) -> some View {
        HStack(spacing: NoopMetrics.space2) {
            RoundedRectangle(cornerRadius: 2, style: .continuous).fill(bands.steps[index].band.color)
                .frame(width: NoopMetrics.space3, height: NoopMetrics.space3)
            Text(days, format: .number).font(StrandFont.headline).monospacedDigit()
                .frame(minWidth: NoopMetrics.space8, alignment: .trailing)
            Text(bands.steps[index].band.title).font(StrandFont.subhead)
            Spacer()
            Text(verbatim: range(index)).font(StrandFont.footnote).monospacedDigit().foregroundStyle(StrandPalette.textSecondary)
        }
        .accessibilityElement(children: .combine)
    }

    private func range(_ index: Int) -> String {
        let range = bands.range(index)
        func text(_ value: Double) -> String { PerformanceFormat.number(value, decimals: bands.decimals) }
        switch (range.low, range.high) {
        case let (low?, high?): return text(low) + "–" + text(high) + unit
        case let (low?, nil): return "≥ " + text(low) + unit
        case let (nil, high?): return "≤ " + text(high) + unit
        case (nil, nil): return ""
        }
    }
}

/// Owns the selection, so dragging across the chart redraws only the chart.
private struct PerformanceTrendChart: View, Equatable {
    let summary: TrendSummary
    let key: String
    let window: Int
    let axis: TrendAxis
    /// Follows `key` and `effortScale`, so it takes no part in the comparison.
    let bands: MetricBands?
    let effortScale: EffortScale
    let unitPreference: String
    @State private var selectedDate: Date?
    /// Width of a character of the figures written over a month.
    @ScaledMetric(relativeTo: .caption2) private var characterWidth: CGFloat = 6.5

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.summary == rhs.summary && lhs.key == rhs.key && lhs.window == rhs.window && lhs.axis == rhs.axis
            && lhs.effortScale == rhs.effortScale && lhs.unitPreference == rhs.unitPreference
    }

    private var selected: TrendSummary.Point? {
        guard let selectedDate else { return summary.points.last }
        return summary.points.min { abs($0.date.timeIntervalSince(selectedDate)) < abs($1.date.timeIntervalSince(selectedDate)) }
    }

    private var drawsBars: Bool { PerformanceTrendView.barMetrics.contains(key) }

    private func chartValue(_ value: Double) -> Double {
        key == "strain" ? UnitFormatter.effortValue(value, scale: effortScale) : value
    }

    private func barColor(_ value: Double) -> Color {
        switch key {
        case "recovery": return bands?.band(for: value)?.color ?? PerformanceDesign.recoveryHigh
        case "strain", "steps_est", "hr_zones13_min", "hr_zones45_min", "strength_min": return PerformanceDesign.effort
        default: return PerformanceDesign.sleep
        }
    }

    @ChartContentBuilder private var backgroundMarks: some ChartContent {
        if let range = summary.typicalRange {
            RectangleMark(xStart: .value("Start", axis.start), xEnd: .value("End", axis.end),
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

    private func figure(_ value: Double) -> some View {
        Text(verbatim: PerformanceFormat.compact(key, value)).font(.caption2).foregroundStyle(StrandPalette.textSecondary)
    }

    @ChartContentBuilder private func marks(_ point: TrendSummary.Point) -> some ChartContent {
        if drawsBars {
            if window == 7 {
                BarMark(x: .value("Day", point.date, unit: .day), y: .value("Measurement", chartValue(point.value)))
                    .foregroundStyle(barColor(point.value))
                    .annotation(position: .top, overflowResolution: .init(x: .fit(to: .chart), y: .fit(to: .chart))) {
                        figure(point.value)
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
                        figure(point.value)
                    }
            } else {
                PointMark(x: .value("Day", point.date), y: .value("Measurement", chartValue(point.value)))
                    .foregroundStyle(PerformanceDesign.sleep)
            }
        }
    }

    // MARK: Six months

    /// The days recede behind their months. No dot on each: there are up to 180.
    @ChartContentBuilder private func fadedMarks(_ point: TrendSummary.Point) -> some ChartContent {
        if drawsBars {
            BarMark(x: .value("Day", point.date, unit: .day), y: .value("Measurement", chartValue(point.value)))
                .foregroundStyle(barColor(point.value).opacity(0.28))
        } else {
            LineMark(x: .value("Day", point.date), y: .value("Measurement", chartValue(point.value)),
                     series: .value("Recorded segment", String(point.segment)))
                .foregroundStyle(PerformanceDesign.sleep.opacity(0.4))
                .lineStyle(StrokeStyle(lineWidth: 1))
        }
    }

    /// One line per month at its average, with the figure over it and its change from the month before under it.
    private func monthMark(_ month: TrendSummary.Month, showsAverage: Bool, showsChange: Bool) -> some ChartContent {
        RuleMark(xStart: .value("Start", month.start), xEnd: .value("End", month.end), y: .value("Average", chartValue(month.average)))
            .foregroundStyle(monthColor(month))
            .lineStyle(StrokeStyle(lineWidth: 3, lineCap: .round))
            .annotation(position: .top, spacing: 2, overflowResolution: .init(x: .fit(to: .chart), y: .fit(to: .chart))) {
                if showsAverage { monthText(monthFigure(month), color: StrandPalette.textPrimary) }
            }
            .annotation(position: .bottom, spacing: 2, overflowResolution: .init(x: .fit(to: .chart), y: .fit(to: .chart))) {
                if showsChange, let change = changeText(month) { monthText(change, color: monthColor(month)) }
            }
    }

    private func monthText(_ text: String, color: Color) -> some View {
        Text(verbatim: text).font(.caption2.weight(.semibold)).monospacedDigit().foregroundStyle(color)
            .padding(.horizontal, 1)
            .background(PerformanceDesign.middle.opacity(0.6), in: RoundedRectangle(cornerRadius: 2, style: .continuous))
    }

    private func monthColor(_ month: TrendSummary.Month) -> Color {
        month.changePercent.map { PerformanceTrendView.changeColor($0, key: key) } ?? StrandPalette.textPrimary
    }

    /// Without "kg" or "°C": a month has room for a number.
    private func monthFigure(_ month: TrendSummary.Month) -> String {
        let text = PerformanceFormat.compact(key, month.average)
        return text.hasSuffix("%") ? text : String(text.prefix { $0 != " " })
    }

    /// Nothing for a month like the one before.
    private func changeText(_ month: TrendSummary.Month) -> String? {
        guard let change = month.changePercent, change != 0 else { return nil }
        return (change > 0 ? "+" : "−") + "\(abs(change)) %"
    }

    /// Which months have room for their figure, and which for the change as well, so no two texts run into each other.
    private var monthRoom: (average: Set<String>, change: Set<String>) {
        // The plot is at least 300 points wide on every iPhone this app runs on.
        let daysPerCharacter = Double(characterWidth) * Double(window) / 300
        let averages = summary.months.map { Double(monthFigure($0).count) * daysPerCharacter }
        let both = summary.months.enumerated().map { max(averages[$0.offset], Double(changeText($0.element)?.count ?? 0) * daysPerCharacter) }
        let full = axis.monthsWithRoom(summary.months, days: both)
        let some = axis.monthsWithRoom(summary.months, days: summary.months.enumerated().map {
            full.contains($0.element.id) ? both[$0.offset] : averages[$0.offset]
        })
        return (some, full.intersection(some))
    }

    private func monthName(_ date: Date) -> String {
        date.formatted(.dateTime.month(.wide).year().locale(AppClock.activeLocale))
    }

    // MARK: Axis

    private func axisLabel(_ date: Date) -> String {
        let locale = AppClock.activeLocale
        if window <= 7 {
            return date.formatted(.dateTime.weekday(.abbreviated).locale(locale)) + "\n" + date.formatted(.dateTime.day().locale(locale))
        }
        if window <= TrendSummary.longestTypicalWindow { return date.formatted(.dateTime.day().month(.abbreviated).locale(locale)) }
        return date.formatted(.dateTime.month(.abbreviated).locale(locale))
    }

    private var spoken: String {
        let days = String(localized: "\(summary.points.count) measured days")
        return ([days] + summary.months.map { monthName($0.start) + " " + PerformanceFormat.value(key, $0.average) }).joined(separator: ", ")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: NoopMetrics.space2) {
            Chart {
                if summary.months.isEmpty {
                    backgroundMarks
                    ForEach(summary.points) { point in marks(point) }
                } else {
                    let room = monthRoom
                    ForEach(summary.points) { point in fadedMarks(point) }
                    ForEach(summary.months) { month in
                        monthMark(month, showsAverage: room.average.contains(month.id), showsChange: room.change.contains(month.id))
                    }
                }
                if let selected {
                    RuleMark(x: .value("Selected day", selected.date)).foregroundStyle(StrandPalette.textSecondary.opacity(0.5))
                }
            }
            .chartXScale(domain: axis.start...axis.end)
            // A line shows the variation; only bars have to start at zero.
            .chartYScale(domain: .automatic(includesZero: drawsBars))
            .chartXSelection(value: $selectedDate)
            .chartXAxis {
                AxisMarks(values: axis.labels) { value in
                    AxisValueLabel(anchor: .top) {
                        if let date = value.as(Date.self) {
                            Text(verbatim: axisLabel(date)).multilineTextAlignment(.center)
                        }
                    }
                }
            }
            .chartYAxis { AxisMarks(position: .leading) }
            .frame(height: PerformanceDesign.chartHeight)
            .accessibilityLabel(PerformanceFormat.title(key))
            .accessibilityValue(spoken)
            if let selected {
                HStack {
                    Text(PerformanceFormat.date(selected.day))
                    Spacer()
                    Text(PerformanceFormat.value(key, selected.value)).font(StrandFont.headline)
                }.font(StrandFont.caption).foregroundStyle(PerformanceDesign.sleep)
                // Also says the average of a month too short on screen to be written over.
                if let month = summary.months.first(where: { selected.day.hasPrefix($0.id) }) {
                    HStack {
                        Text(verbatim: monthName(month.start))
                        Spacer()
                        Text("Average")
                        Text(PerformanceFormat.value(key, month.average)).font(StrandFont.subhead).monospacedDigit()
                    }.font(StrandFont.caption).foregroundStyle(StrandPalette.textSecondary)
                }
            }
        }
    }
}
#endif
