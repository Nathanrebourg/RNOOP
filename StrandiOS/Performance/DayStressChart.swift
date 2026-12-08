#if os(iOS)
import SwiftUI
import Charts
import StrandDesign

/// Home stress curve: real clock axis, a sleep band (moon) and exertion bands instead of silent holes.
struct DayStressChart: View {
    let series: DayStressSeries
    let dayStart: Date
    let now: Date

    var body: some View {
        let ramp = LinearGradient(colors: Array(StressRamp.stops.map(\.color).reversed()), startPoint: .top, endPoint: .bottom)
        Chart {
            ForEach(series.sleep) { span in
                RectangleMark(xStart: .value("Start", span.start), xEnd: .value("End", span.end),
                              yStart: .value("Low", 0), yEnd: .value("High", 3))
                    .foregroundStyle(PerformanceActivityStyle.sleepPill.opacity(0.14))
                PointMark(x: .value("Mid", span.start.addingTimeInterval(span.end.timeIntervalSince(span.start) / 2)), y: .value("Icon", 2.85))
                    .symbolSize(0)
                    .annotation(position: .overlay) {
                        Image(systemName: "moon.fill").font(.system(size: 11)).foregroundStyle(PerformanceActivityStyle.sleepPill)
                    }
            }
            ForEach(series.exertion) { span in
                RectangleMark(xStart: .value("Start", max(span.start, dayStart)), xEnd: .value("End", min(span.end, now)),
                              yStart: .value("Low", 0), yEnd: .value("High", 3))
                    .foregroundStyle(PerformanceDesign.recoveryMedium.opacity(0.10))
                PointMark(x: .value("Mid", span.start.addingTimeInterval(span.end.timeIntervalSince(span.start) / 2)), y: .value("Icon", 2.85))
                    .symbolSize(0)
                    .annotation(position: .overlay) {
                        Image(systemName: "figure.walk").font(.system(size: 11)).foregroundStyle(PerformanceDesign.recoveryMedium)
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
