#if os(iOS)
import SwiftUI
import Charts
import StrandDesign
import WhoopStore
import StrandAnalytics

extension PerformanceContext.Domain {
    var title: String {
        switch self {
        case .today: String(localized: "Today")
        case .sleep: String(localized: "Sleep")
        case .recovery: String(localized: "Recovery")
        case .effort: String(localized: "Strain")
        case .health: String(localized: "Health")
        case .activities: String(localized: "Activities")
        case .trend: String(localized: "Trends")
        }
    }
    var metricKey: String {
        switch self { case .sleep: "sleep_performance"; case .recovery: "recovery"; case .effort: "strain"; default: "" }
    }
    func tint(score: Double? = nil) -> Color {
        switch self {
        case .sleep: return PerformanceDesign.sleep
        case .effort, .activities: return PerformanceDesign.effort
        case .recovery:
            guard let score else { return PerformanceDesign.recoveryHigh }
            return score >= 67 ? PerformanceDesign.recoveryHigh : score >= 34 ? PerformanceDesign.recoveryMedium : PerformanceDesign.recoveryLow
        default: return PerformanceDesign.coach
        }
    }
}

enum PerformanceFormat {
    static func number(_ value: Double?, decimals: Int = 0) -> String {
        guard let value = PerformanceContext.finite(value) else { return "—" }
        return value.formatted(.number.precision(.fractionLength(decimals)).locale(AppClock.activeLocale))
    }
    static func duration(_ value: Double?) -> String {
        guard let value = PerformanceContext.finite(value), value >= 0 else { return "—" }
        let minutes = Int(value.rounded())
        return String(format: "%d:%02d", minutes / 60, minutes % 60)
    }
    /// A session's length to the second, "0:52:31", from seconds. `duration` takes minutes.
    static func elapsed(_ seconds: Double?) -> String {
        guard let seconds = PerformanceContext.finite(seconds), seconds >= 0 else { return "—" }
        return ActiveWorkoutClock.full(Int(seconds.rounded()))
    }
    static func date(_ day: String) -> String {
        guard let date = PerformanceSnapshotModel.localNoon(day) else { return day }
        return date.formatted(.dateTime.weekday(.wide).day().month(.wide).locale(AppClock.activeLocale))
    }
    static func clock(_ timestamp: Int) -> String {
        Date(timeIntervalSince1970: TimeInterval(timestamp)).formatted(.dateTime.hour().minute().locale(AppClock.activeLocale))
    }
    static var effortScale: EffortScale { UnitPrefs.resolveEffortScale(UserDefaults.standard.string(forKey: UnitPrefs.effortScaleKey) ?? "") }
    static func effort(_ value: Double?) -> String {
        number(value.map { UnitFormatter.effortValue($0, scale: effortScale) }, decimals: effortScale == .whoop ? 1 : 0)
    }
    static func metric(_ key: String) -> MetricDescriptor? { MetricCatalog.metric(key: key, source: Repository.whoopSource) ?? MetricCatalog.all.first { $0.key == key } }
    static func title(_ key: String) -> String {
        switch PerformanceContext.canonicalMetric(key) {
        case "sleep_performance": String(localized: "Sleep")
        case "recovery": String(localized: "Recovery")
        case "strain": String(localized: "Strain")
        case "hrv": String(localized: "Heart rate variability")
        case "rhr": String(localized: "Resting heart rate")
        case "resp_rate": String(localized: "Respiratory rate")
        case "stress": String(localized: "Stress estimate")
        case "sleep_restorative_min": String(localized: "Restorative sleep")
        default: metric(key)?.title ?? key
        }
    }
    static func value(_ key: String, _ value: Double?) -> String {
        guard let value = PerformanceContext.finite(value) else { return "—" }
        if key == "strain" { return effort(value) }
        if key.hasSuffix("_min") { return duration(value) }
        let system = UnitSystem(rawValue: UserDefaults.standard.string(forKey: UnitPrefs.systemKey) ?? "") ?? .metric
        let temperature = UnitPrefs.resolveTemperature(system: system, override: UserDefaults.standard.string(forKey: UnitPrefs.temperatureKey) ?? "")
        guard let descriptor = metric(PerformanceContext.canonicalMetric(key)) else { return number(value) }
        if descriptor.unit == "kg" || descriptor.unit == "°C" {
            return descriptor.format(value, system: system, temperature: temperature, effortScale: effortScale)
        }
        let unit = descriptor.key == "resp_rate" ? String(localized: "breaths/min") : descriptor.unit == "steps" ? String(localized: "steps") : descriptor.unit
        return number(value, decimals: descriptor.decimals) + (unit.isEmpty ? "" : " " + unit)
    }
    /// The same figure over a bar or a point, where only a percentage and a converted unit are written out.
    static func compact(_ key: String, _ value: Double) -> String {
        if key == "strain" || key.hasSuffix("_min") { return self.value(key, value) }
        guard let descriptor = metric(PerformanceContext.canonicalMetric(key)) else { return number(value) }
        return ["%", "kg", "°C"].contains(descriptor.unit) ? self.value(key, value) : number(value, decimals: descriptor.decimals)
    }
}

struct DatedPerformanceScoreRing: View {
    let domain: PerformanceContext.Domain
    let value: Double?
    var large = false
    /// Effort target on the stored 0–100 axis (draws a marker on the ring); nil for other rings.
    var target: Double? = nil
    @ScaledMetric(relativeTo: .largeTitle) private var scoreSize = PerformanceDesign.scoreSize
    // Scores, including effort, arrive on the stored 0–100 axis. The display formatter
    // converts effort to 0–21; both axes therefore have the same ring fraction.
    private var fraction: Double { min(1, max(0, (PerformanceContext.finite(value) ?? 0) / 100)) }
    var body: some View {
        ZStack {
            Circle().stroke(StrandPalette.textPrimary.opacity(0.09), lineWidth: large ? PerformanceDesign.largeStroke : PerformanceDesign.smallStroke)
            if let target = PerformanceContext.finite(target) {
                GeometryReader { geo in
                    let angle = (NoopMetrics.performanceRingRotation + min(1, max(0, target / 100)) * 360) * .pi / 180
                    let radius = min(geo.size.width, geo.size.height) / 2
                    Capsule().fill(StrandPalette.textPrimary)
                        .frame(width: large ? 4 : 3, height: (large ? PerformanceDesign.largeStroke : PerformanceDesign.smallStroke) + 6)
                        .rotationEffect(.radians(angle + .pi / 2))
                        .position(x: geo.size.width / 2 + radius * cos(angle), y: geo.size.height / 2 + radius * sin(angle))
                }
            }
            if value != nil {
                Circle().trim(from: 0, to: fraction)
                    .stroke(domain.tint(score: value), style: StrokeStyle(lineWidth: large ? PerformanceDesign.largeStroke : PerformanceDesign.smallStroke, lineCap: .round))
                    .rotationEffect(.degrees(NoopMetrics.performanceRingRotation))
                    .shadow(color: domain.tint(score: value).opacity(0.3), radius: NoopMetrics.space2)
            }
            VStack(spacing: NoopMetrics.space2) {
                if large { Text(verbatim: "NROOP").font(StrandFont.overline).tracking(PerformanceDesign.labelTracking).foregroundStyle(StrandPalette.textSecondary) }
                HStack(alignment: .firstTextBaseline, spacing: 0) {
                    Text(domain == .effort ? PerformanceFormat.effort(value) : PerformanceFormat.number(value))
                        .font(StrandFont.rounded(large ? min(scoreSize, PerformanceDesign.scoreSize * 1.5) : PerformanceDesign.compactScoreSize))
                    if domain != .effort, value != nil {
                        Text(verbatim: "%").font(StrandFont.rounded(large ? PerformanceDesign.suffixSize : PerformanceDesign.compactSuffixSize))
                    }
                }.foregroundStyle(StrandPalette.textPrimary).monospacedDigit().minimumScaleFactor(0.7).lineLimit(1)
                if large { Text(domain.title.uppercased()).font(StrandFont.overline).tracking(PerformanceDesign.labelTracking) }
            }
        }
        .padding(large ? NoopMetrics.space2 : NoopMetrics.space1)
        .frame(maxWidth: large ? PerformanceDesign.largeRing : PerformanceDesign.smallRing)
        .aspectRatio(1, contentMode: .fit)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(domain.title), \(domain == .effort ? PerformanceFormat.effort(value) : PerformanceFormat.number(value))")
    }
}

/// The dashed band that marks a usual range, on a share bar and in its legend.
struct PerformanceTypicalBand: View {
    var body: some View {
        RoundedRectangle(cornerRadius: 2, style: .continuous)
            .fill(StrandPalette.textPrimary.opacity(0.14))
            .overlay(RoundedRectangle(cornerRadius: 2, style: .continuous)
                .strokeBorder(StrandPalette.textPrimary.opacity(0.8), style: StrokeStyle(lineWidth: 1, dash: [3, 2])))
    }
}

/// A share of a whole: a hatched track, the solid part, and optionally the user's usual range over both.
struct PerformanceShareBar: View {
    let fraction: Double
    let color: Color
    var typical: ClosedRange<Double>? = nil

    var body: some View {
        GeometryReader { geometry in
            let width = geometry.size.width
            ZStack(alignment: .leading) {
                StageHatchedTrack().clipShape(RoundedRectangle(cornerRadius: 3, style: .continuous))
                RoundedRectangle(cornerRadius: 3, style: .continuous).fill(color)
                    .frame(width: width * CGFloat(min(1, max(0, fraction))))
                if let typical {
                    let band = bandFrame(typical, width: width)
                    PerformanceTypicalBand().frame(width: band.width).offset(x: band.minX)
                }
            }
        }
        .frame(height: NoopMetrics.space3)
        .accessibilityHidden(true)
    }

    /// Never thinner than its own dashes (a very regular night has a range a few points wide), and kept inside
    /// the track.
    private func bandFrame(_ range: ClosedRange<Double>, width: CGFloat) -> CGRect {
        let low = min(1, max(0, range.lowerBound)), high = min(1, max(0, range.upperBound))
        let band = min(width, max(NoopMetrics.space2, width * CGFloat(high - low)))
        let middle = width * CGFloat(low + high) / 2
        return CGRect(x: min(width - band, max(0, middle - band / 2)), y: 0, width: band, height: 0)
    }
}

/// Which way today sits from its 30-day average. Coloured only when that direction is known to be good or not;
/// the figures beside it already say it in words, so it is silent for VoiceOver.
struct PerformanceTrendArrow: View {
    let direction: Int
    var favorable: Bool? = nil
    var body: some View {
        Image(systemName: direction > 0 ? "arrowtriangle.up.fill" : "arrowtriangle.down.fill")
            .font(StrandFont.footnote)
            .foregroundStyle(favorable.map { $0 ? PerformanceDesign.recoveryHigh : PerformanceDesign.recoveryMedium }
                             ?? StrandPalette.textSecondary)
            .accessibilityHidden(true)
    }
}

extension MetricBands.Band {
    var title: String {
        switch self {
        case .optimal: String(localized: "Optimal")
        case .sufficient: String(localized: "Sufficient")
        case .poor: String(localized: "Poor")
        case .green: String(localized: "Green")
        case .yellow: String(localized: "Yellow")
        case .red: String(localized: "Red")
        case .allOut: String(localized: "All out")
        case .strenuous: String(localized: "Strenuous")
        case .moderate: String(localized: "Moderate")
        case .light: String(localized: "Light")
        }
    }
    /// Good to bad for a score; one blue, stronger with the effort, which is neither.
    var color: Color {
        switch self {
        case .optimal, .green: PerformanceDesign.recoveryHigh
        case .sufficient, .yellow: PerformanceDesign.recoveryMedium
        case .poor, .red: PerformanceDesign.recoveryLow
        case .allOut: PerformanceDesign.effort
        case .strenuous: PerformanceDesign.effort.opacity(0.7)
        case .moderate: PerformanceDesign.effort.opacity(0.45)
        case .light: PerformanceDesign.effort.opacity(0.25)
        }
    }
}

struct PerformanceMeasureRow: View {
    let title: String
    let value: String
    var caption: String? = nil
    var symbol = "waveform.path.ecg"
    /// Optional "30-day average" read-out under the value, with the direction of today vs that average.
    var baseline: String? = nil
    var direction = 0
    var favorable: Bool? = nil
    /// Optional WHOOP-style band pill (Poor / Sufficient / Optimal).
    var badge: MetricBands.Band? = nil
    /// Optional 7-day sparkline of real daily values (oldest first).
    var spark: [Double] = []
    var body: some View {
        HStack(spacing: NoopMetrics.space3) {
            Image(systemName: symbol).font(StrandFont.subhead).foregroundStyle(PerformanceDesign.sleep).frame(width: NoopMetrics.space6)
            VStack(alignment: .leading, spacing: NoopMetrics.space1) {
                Text(title).font(StrandFont.subhead).foregroundStyle(StrandPalette.textPrimary)
                if let badge {
                    Text(badge.title).font(StrandFont.overline)
                        .padding(.horizontal, NoopMetrics.space2).padding(.vertical, 2)
                        .foregroundStyle(badge.color)
                        .background(badge.color.opacity(0.15), in: Capsule())
                }
                if let caption { Text(caption).font(StrandFont.footnote).foregroundStyle(StrandPalette.textSecondary).fixedSize(horizontal: false, vertical: true) }
            }
            Spacer(minLength: NoopMetrics.space2)
            if spark.count >= 2 {
                PerformanceMiniSparkline(values: spark).frame(width: 56, height: 24).accessibilityHidden(true)
            }
            VStack(alignment: .trailing, spacing: 2) {
                Text(value).font(StrandFont.title2).foregroundStyle(StrandPalette.textPrimary).monospacedDigit().minimumScaleFactor(0.7)
                if let baseline {
                    HStack(spacing: 2) {
                        if direction != 0 {
                            if let favorable {
                                PerformanceTrendArrow(direction: direction, favorable: favorable)
                            } else {
                                Image(systemName: direction > 0 ? "arrowtriangle.up.fill" : "arrowtriangle.down.fill")
                            }
                        }
                        Text(baseline).monospacedDigit()
                    }
                    .font(StrandFont.footnote).foregroundStyle(StrandPalette.textSecondary)
                    .lineLimit(1).minimumScaleFactor(0.7)
                }
            }
            Image(systemName: "chevron.right").font(StrandFont.footnote).foregroundStyle(StrandPalette.textSecondary)
        }.padding(.vertical, NoopMetrics.space3).contentShape(Rectangle())
    }
}

/// WHOOP-like colours for the Today's Activities rows (own values, tuned to the reference look).
enum PerformanceActivityStyle {
    static let row = Color(red: 0.13, green: 0.15, blue: 0.17)
    static let sleepPill = Color(red: 0.42, green: 0.53, blue: 0.64)
    static let workoutPill = Color(red: 0.0, green: 0.58, blue: 0.91)
    static let timeBar = Color(red: 0.25, green: 0.62, blue: 0.95)
}

/// Today's Activities row: coloured pill (icon + value), uppercase name, start/end stacked by a thin bar.
struct PerformanceActivityCard: View {
    let badge: String
    let badgeColor: Color
    let symbol: String
    let title: String
    let start: String
    let end: String
    var body: some View {
        HStack(spacing: NoopMetrics.space3) {
            HStack(spacing: 6) {
                Image(systemName: symbol).font(.system(size: 15, weight: .semibold))
                Text(badge).font(.system(size: 17, weight: .bold, design: .rounded)).monospacedDigit()
                    .lineLimit(1).minimumScaleFactor(0.6)
            }
            .foregroundStyle(.white)
            .frame(width: 92, height: 40)
            .background(badgeColor, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
            Text(title.uppercased()).font(.system(size: 14, weight: .bold)).tracking(0.6)
                .foregroundStyle(StrandPalette.textPrimary).lineLimit(1).minimumScaleFactor(0.7)
            Spacer(minLength: NoopMetrics.space2)
            VStack(alignment: .trailing, spacing: 6) {
                Text(start)
                Text(end)
            }
            .font(.system(size: 12, weight: .medium)).monospacedDigit()
            .foregroundStyle(StrandPalette.textSecondary)
            RoundedRectangle(cornerRadius: 1).fill(PerformanceActivityStyle.timeBar).frame(width: 2, height: 34)
        }
        .padding(.horizontal, NoopMetrics.space3).padding(.vertical, 10)
        .background(PerformanceActivityStyle.row, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        .contentShape(Rectangle())
    }
}

/// WHOOP-style strap battery read-out: "60%" next to a small rounded strap glyph filled to the level.
struct StrapBatteryGlyph: View {
    let percent: Double?
    private var validPercent: Double? {
        guard let percent, percent.isFinite else { return nil }
        return min(max(percent, 0), 100)
    }
    var body: some View {
        HStack(spacing: 5) {
            Text(validPercent.map { "\(Int($0.rounded()))%" } ?? "—")
                .font(.system(size: 12, weight: .semibold)).monospacedDigit()
                .foregroundStyle(StrandPalette.textSecondary)
            ZStack(alignment: .bottom) {
                RoundedRectangle(cornerRadius: 5, style: .continuous)
                    .strokeBorder(StrandPalette.textPrimary.opacity(0.85), lineWidth: 1.5)
                if let validPercent {
                    let level = min(max(validPercent / 100, 0.08), 1)
                    RoundedRectangle(cornerRadius: 2.5, style: .continuous)
                        .fill(validPercent <= 20 ? PerformanceDesign.recoveryLow : PerformanceDesign.recoveryHigh)
                        .frame(width: 8, height: 15 * level)
                        .padding(.bottom, 3.5)
                }
            }
            .frame(width: 15, height: 22)
            // the clasp, so it reads as a strap rather than a phone battery
            .overlay(alignment: .trailing) {
                RoundedRectangle(cornerRadius: 1).fill(StrandPalette.textPrimary.opacity(0.85))
                    .frame(width: 2.5, height: 7).offset(x: 3)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(validPercent.map { String(localized: "Strap battery \(Int($0.rounded())) percent") } ?? String(localized: "Strap battery unavailable"))
    }
}

/// NROOP coach button: a dark circle, thin light ring and a clean "N" monogram (own mark).
/// Lightweight sparkline (one Path, no Charts view) for the dashboard rows.
struct PerformanceMiniSparkline: View {
    let values: [Double]
    var body: some View {
        Canvas { context, size in
            let finite = values.filter(\.isFinite)
            guard let low = finite.min(), let high = finite.max(), finite.count >= 2 else { return }
            let span = max(high - low, 0.0001)
            var path = Path()
            for (index, value) in finite.enumerated() {
                let point = CGPoint(x: size.width * CGFloat(index) / CGFloat(finite.count - 1),
                                    y: size.height * (1 - CGFloat((value - low) / span)))
                if index == 0 { path.move(to: point) } else { path.addLine(to: point) }
            }
            context.stroke(path, with: .color(PerformanceDesign.sleep), style: StrokeStyle(lineWidth: 1.6, lineCap: .round, lineJoin: .round))
        }
    }
}

struct PerformanceCoachSymbol: View {
    var diameter: CGFloat = PerformanceDesign.coachSymbolDiameter
    var body: some View {
        ZStack {
            Circle().fill(Color(red: 0.09, green: 0.10, blue: 0.13))
            Circle().strokeBorder(Color.white.opacity(0.55), lineWidth: max(1, diameter / 32))
            Text(verbatim: "N").font(.system(size: diameter * 0.44, weight: .semibold, design: .rounded))
                .foregroundStyle(.white)
        }
        .frame(width: diameter, height: diameter)
        .accessibilityHidden(true)
    }
}

struct PerformanceCoachLink: View {
    let context: PerformanceContext
    @EnvironmentObject private var router: NavRouter
    @AppStorage("noop.coachEnabled") private var enabled = true
    var body: some View {
        if enabled {
            Button { router.openPerformanceCoach(context) } label: {
                HStack(spacing: NoopMetrics.space3) {
                    PerformanceCoachSymbol()
                    VStack(alignment: .leading, spacing: NoopMetrics.space1) {
                        Text(String(localized: "Discuss with Coach")).font(StrandFont.subhead)
                        Text(PerformanceFormat.date(context.day)).font(StrandFont.footnote).foregroundStyle(StrandPalette.textSecondary)
                    }
                    Spacer()
                    Image(systemName: "chevron.right").font(StrandFont.footnote)
                }
                .foregroundStyle(StrandPalette.textPrimary).padding(NoopMetrics.space4)
                .background(PerformanceDesign.coach.opacity(0.06), in: RoundedRectangle(cornerRadius: PerformanceDesign.panelRadius))
                .overlay(RoundedRectangle(cornerRadius: PerformanceDesign.panelRadius).strokeBorder(PerformanceDesign.coach.opacity(0.3), lineWidth: NoopMetrics.hairlineWidth))
            }.buttonStyle(.plain)
        }
    }
}
/// The existing detailed explorer provides the complete history beyond the selected day.
struct PerformanceFullHistoryLink: View {
    let key: String
    var body: some View {
        NavigationLink(value: TabRoute.metricSourced(key: key, source: Repository.whoopSource)) {
            PerformancePanel {
                PerformanceMeasureRow(title: String(localized: "View full history"), value: "",
                                      caption: String(localized: "Charts, history and comparisons"),
                                      symbol: "chart.xyaxis.line")
            }
        }.buttonStyle(.plain)
    }
}

struct PerformanceReadError: View {
    let retry: () -> Void
    var body: some View {
        PerformancePanel {
            VStack(alignment: .leading, spacing: NoopMetrics.space2) {
                Label("Some measurements could not be read", systemImage: "exclamationmark.circle")
                    .font(StrandFont.headline)
                Button("Try again", action: retry).font(StrandFont.subhead)
            }
        }
    }
}

struct PerformanceLegacyContextReset: ViewModifier {
    @EnvironmentObject private var router: NavRouter
    func body(content: Content) -> some View {
        content.onAppear { router.performanceContext = nil }
    }
}
#endif

#if os(iOS)
/// Holds the LiveState reference WITHOUT subscribing to it, so the big dashboard body does not
/// re-run on every heart-rate or R-R packet (about once a second).
final class LiveStateBox {
    var state: LiveState?
    /// Held without observing: the dashboard only calls actions on these, never renders their fast-changing state.
    var ble: BLEManager?
    var router: NavRouter?
    var intelligence: IntelligenceEngine?
    var pendingPerformanceContext: PerformanceContext?
    /// Last completed task IDs & timestamps so returning to the Home tab skips redundant DB/analytics re-runs.
    var lastStressTask: (id: String, at: Date)?
    var lastDayHRTask: (id: String, at: Date)?
    var lastLiveEffortTask: (id: String, at: Date)?
    var lastPlanKey: String?
    var lastHydrationKey: String?

    @MainActor
    func syncPerformanceContext(_ context: PerformanceContext) {
        pendingPerformanceContext = context
        if let router, router.performanceContext != context {
            router.performanceContext = context
        }
    }
}

/// Zero-size leaf that captures fast-changing environment objects into a `LiveStateBox`. It re-renders
/// on their ticks, but draws nothing, so the giant Home scroll view does not.
struct LiveStateCapture: View {
    let box: LiveStateBox
    @EnvironmentObject private var live: LiveState
    @EnvironmentObject private var ble: BLEManager
    @EnvironmentObject private var router: NavRouter
    @EnvironmentObject private var intelligence: IntelligenceEngine
    private func capture() {
        box.state = live
        box.ble = ble
        box.router = router
        box.intelligence = intelligence
        if let pending = box.pendingPerformanceContext, router.performanceContext != pending {
            router.performanceContext = pending
        }
    }
    var body: some View {
        Color.clear.frame(width: 0, height: 0)
            .onAppear { capture() }
            .task(id: ObjectIdentifier(live)) { capture() }
    }
}

/// Leaf view for the unscored-today recalculate status: only this small block observes `IntelligenceEngine`,
/// so background `analyzeRecent` bursts after sync do not re-render the whole Home scroll view.
struct RecalcStatusLeaf: View {
    let recalcPhase: String?
    let recalcResult: String?
    let onRecalculate: () -> Void
    @EnvironmentObject private var intelligence: IntelligenceEngine
    var body: some View {
        if let note = intelligence.note, !note.isEmpty {
            Text(note).font(StrandFont.caption).foregroundStyle(StrandPalette.textTertiary)
                .fixedSize(horizontal: false, vertical: true)
        }
        if let result = recalcResult {
            Text(result).font(StrandFont.caption).foregroundStyle(StrandPalette.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        Button(action: onRecalculate) {
            Label(recalcPhase ?? (intelligence.computing ? String(localized: "Calculating today's scores…") : String(localized: "Recalculate today")),
                  systemImage: "arrow.clockwise").font(StrandFont.subhead)
        }
        .disabled(recalcPhase != nil || intelligence.computing)
    }
}

/// Strap battery read-out as a leaf: only this small view observes the (fast-changing) LiveState.
struct StrapBatteryLeaf: View {
    let box: LiveStateBox
    @EnvironmentObject private var live: LiveState
    var body: some View {
        StrapBatteryGlyph(percent: live.activeIsWhoop ? live.batteryPct : nil)
    }
}

/// The "why is today unscored" sentence, from real state only, as a leaf for the same reason.
struct UnscoredReasonLabel: View {
    let nightDetected: Bool
    @EnvironmentObject private var live: LiveState
    @EnvironmentObject private var intelligence: IntelligenceEngine
    var body: some View {
        Label(reason, systemImage: "info.circle")
            .font(StrandFont.footnote).foregroundStyle(StrandPalette.textSecondary)
            .fixedSize(horizontal: false, vertical: true)
    }
    private var reason: String {
        if intelligence.computing {
            return String(localized: "Calculating today's scores…")
        } else if live.backfilling {
            return String(localized: "Syncing last night from the strap…")
        } else if nightDetected {
            return String(localized: "Night detected, today's scores are not calculated yet.")
        } else if !live.connected {
            return String(localized: "Strap not connected: last night is not synced yet.")
        } else if let last = live.lastSyncedAt {
            let time = Date(timeIntervalSince1970: last).formatted(.dateTime.hour().minute().locale(AppClock.activeLocale))
            return String(localized: "No sleep detected for last night (last strap sync \(time)).")
        }
        return String(localized: "Last night is not synced yet.")
    }
}
#endif

#if os(iOS)
/// Opaque band behind the status bar that fades into the content below. Static (no scroll tracking),
/// so it costs nothing per scroll frame.
struct StatusBarScrim: View {
    var body: some View {
        GeometryReader { geo in
            let inset = geo.safeAreaInsets.top
            VStack(spacing: 0) {
                PerformanceDesign.top.frame(height: inset)
                LinearGradient(colors: [PerformanceDesign.top, PerformanceDesign.top.opacity(0)],
                               startPoint: .top, endPoint: .bottom).frame(height: 8)
            }
            .offset(y: -inset)
        }
        .frame(height: 0)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}
#endif
