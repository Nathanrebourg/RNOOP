#if os(iOS)
import SwiftUI
import Charts
import StrandDesign

/// Home stress curve: real clock axis, a sleep band (moon) and exertion bands instead of silent holes.
struct DayStressChart: View {
    let series: DayStressSeries
    let dayStart: Date
    let now: Date

    private func bandColor(_ kind: DayStressSeries.Span.Kind) -> Color {
        switch kind {
        case .sleep: return PerformanceActivityStyle.sleepPill
        case .workout: return PerformanceActivityStyle.workoutPill
        case .detected: return PerformanceDesign.recoveryMedium
        }
    }

    var body: some View {
        // Colours follow the Low / Medium / High thresholds (1 and 2 on the 0–3 axis): blue, green, amber.
        let ramp = LinearGradient(stops: [
            .init(color: StressRamp.tense, location: 0.0), .init(color: StressRamp.tense, location: 0.30),
            .init(color: StressRamp.steady, location: 0.38), .init(color: StressRamp.steady, location: 0.62),
            .init(color: StressRamp.calm, location: 0.70), .init(color: StressRamp.calm, location: 1.0),
        ], startPoint: .top, endPoint: .bottom)
        Chart {
            ForEach(series.bands) { span in
                let tint = bandColor(span.kind)
                RectangleMark(xStart: .value("Start", max(span.start, dayStart)), xEnd: .value("End", min(span.end, now)),
                              yStart: .value("Low", 0), yEnd: .value("High", 3))
                    .foregroundStyle(tint.opacity(span.kind == .detected ? 0.10 : 0.14))
                PointMark(x: .value("Mid", Date(timeIntervalSince1970: (max(span.start, dayStart).timeIntervalSince1970
                                                                         + min(span.end, now).timeIntervalSince1970) / 2)),
                          y: .value("Icon", 2.85))
                    .symbolSize(0)
                    .annotation(position: .overlay) {
                        Image(systemName: span.symbol).font(.system(size: 11)).foregroundStyle(tint)
                    }
            }
            ForEach(series.points) { point in
                AreaMark(x: .value("Time", point.date), y: .value("Stress", point.level), series: .value("Segment", point.segment))
                    .foregroundStyle(StressRamp.calm.opacity(0.12))
                    .interpolationMethod(.monotone)
                LineMark(x: .value("Time", point.date), y: .value("Stress", point.level), series: .value("Segment", point.segment))
                    .foregroundStyle(ramp)
                    .lineStyle(StrokeStyle(lineWidth: 2.2, lineCap: .round, lineJoin: .round))
                    .interpolationMethod(.monotone)
            }
        }
        .chartXScale(domain: dayStart...max(now, dayStart.addingTimeInterval(3_600)))
        .chartYScale(domain: 0...3)
        .chartYAxis { AxisMarks(position: .trailing, values: [1.0, 2.0]) { _ in AxisGridLine(stroke: StrokeStyle(lineWidth: 0.5, dash: [3, 3])) } }
        .chartXAxis {
            AxisMarks(values: .stride(by: .hour, count: 6)) { _ in
                AxisGridLine(stroke: StrokeStyle(lineWidth: 0.5, dash: [2, 3]))
                AxisValueLabel(format: .dateTime.hour())
            }
        }
        .frame(height: 110)
        .accessibilityLabel(Text("Stress through the day"))
    }
}
#endif

#if os(iOS)
extension StressBand {
    /// Solid colour for the band label: blue (low), green (medium), amber (high), same anchors as the curve.
    var tint: Color {
        switch self {
        case .low: return StressRamp.calm
        case .medium: return StressRamp.steady
        case .high: return StressRamp.tense
        }
    }
}
#endif
