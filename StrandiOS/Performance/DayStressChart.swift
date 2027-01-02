#if os(iOS)
import SwiftUI
import Charts
import StrandDesign

/// Home stress curve: real clock axis, one sleep band (moon), line coloured by Low / Medium / High.
/// Equatable so unrelated dashboard updates skip re-laying out the chart.
struct DayStressChart: View, Equatable {
    let series: DayStressSeries
    private var dayStart: Date { series.dayStart }
    private var now: Date { series.now }

    private func bandColor(_ kind: DayStressSeries.Span.Kind) -> Color {
        switch kind {
        case .sleep: return PerformanceActivityStyle.sleepPill
        case .workout: return PerformanceActivityStyle.workoutPill
        case .detected: return PerformanceDesign.recoveryMedium
        }
    }

    var body: some View {
        Chart {
            ForEach(series.bands) { span in
                let bandStart = max(span.start, dayStart)
                let bandEnd = min(span.end, now)
                if bandEnd > bandStart {
                    let tint = bandColor(span.kind)
                    RectangleMark(xStart: .value("Start", bandStart), xEnd: .value("End", bandEnd),
                                  yStart: .value("Low", 0), yEnd: .value("High", 3))
                        .foregroundStyle(tint.opacity(span.kind == .detected ? 0.10 : 0.14))
                    PointMark(x: .value("Mid", Date(timeIntervalSince1970: (bandStart.timeIntervalSince1970
                                                                             + bandEnd.timeIntervalSince1970) / 2)),
                              y: .value("Icon", 2.85))
                        .symbolSize(0)
                        .annotation(position: .overlay) {
                            Image(systemName: span.symbol).font(.system(size: 11)).foregroundStyle(tint)
                        }
                }
            }
            ForEach(series.points) { point in
                AreaMark(x: .value("Time", point.date), y: .value("Stress", point.level), series: .value("Segment", point.segment))
                    .foregroundStyle(StressRamp.calm.opacity(0.10))
                    .interpolationMethod(.linear)
            }
            // One solid colour per Low / Medium / High run: what you see is what the totals count.
            ForEach(series.runs) { point in
                LineMark(x: .value("Time", point.date), y: .value("Stress", point.level), series: .value("Run", point.run))
                    .foregroundStyle(point.band.tint)
                    .lineStyle(StrokeStyle(lineWidth: 2.2, lineCap: .round, lineJoin: .round))
                    .interpolationMethod(.linear)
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
