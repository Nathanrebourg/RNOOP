#if os(iOS)
import SwiftUI
import StrandDesign

/// One weekly trend the way WHOOP draws it: seven columns whatever was measured, the figure over each bar or point, and
/// the page's own day on a lighter column. The card opens the metric's trend.
struct PerformanceWeekChart: View, Identifiable {
    enum Mark { case bars, line }

    /// The metric the card opens.
    let id: String
    let title: String
    let data: WeekChartData
    var mark = Mark.bars
    /// From the day's figure to the colour of each of its parts, the bottom one first.
    let colors: (Double) -> [Color]
    /// The names of those parts, when there are several.
    var parts: [String] = []
    var note: String? = nil

    @ScaledMetric(relativeTo: .footnote) private var figureHeight: CGFloat = 18

    private var day: String { data.days.last?.id ?? "" }

    var body: some View {
        if let context = PerformanceContext(day: day, domain: .trend, metric: id) {
            NavigationLink(value: TabRoute.performance(context)) {
                PerformancePanel {
                    VStack(alignment: .leading, spacing: NoopMetrics.space3) {
                        HStack {
                            Text(title).font(StrandFont.headline)
                            Spacer()
                            Image(systemName: "chevron.right").font(StrandFont.footnote).foregroundStyle(StrandPalette.textSecondary)
                        }
                        if parts.count > 1 { legend }
                        HStack(spacing: 0) {
                            ForEach(Array(data.days.enumerated()), id: \.element.id) { index, _ in column(index) }
                        }
                        .accessibilityElement(children: .ignore)
                        .accessibilityLabel(spoken)
                        if let note {
                            Text(note).font(StrandFont.footnote).foregroundStyle(StrandPalette.textSecondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
            }
            .buttonStyle(.plain).foregroundStyle(StrandPalette.textPrimary)
        }
    }

    private var legend: some View {
        let colors = colors(0)
        return HStack(spacing: NoopMetrics.space3) {
            ForEach(Array(parts.enumerated()), id: \.offset) { index, name in
                HStack(spacing: NoopMetrics.space1) {
                    RoundedRectangle(cornerRadius: 2, style: .continuous).fill(colors[min(index, colors.count - 1)])
                        .frame(width: NoopMetrics.space2, height: NoopMetrics.space2)
                    Text(name).font(StrandFont.footnote).foregroundStyle(StrandPalette.textSecondary)
                }
            }
        }
    }

    private func column(_ index: Int) -> some View {
        let day = data.days[index]
        let isPageDay = index == data.days.count - 1
        return VStack(spacing: NoopMetrics.space1) {
            GeometryReader { geometry in
                switch mark {
                case .bars: bar(day, size: geometry.size)
                case .line: point(index, size: geometry.size)
                }
            }
            .frame(height: PerformanceDesign.compactChartHeight)
            VStack(spacing: 0) {
                Text(day.date.formatted(.dateTime.weekday(.abbreviated).locale(AppClock.activeLocale)))
                Text(day.date.formatted(.dateTime.day().locale(AppClock.activeLocale)))
            }
            .font(StrandFont.overline).monospacedDigit().lineLimit(1).minimumScaleFactor(0.7)
            .foregroundStyle(isPageDay ? StrandPalette.textPrimary : StrandPalette.textSecondary)
        }
        .padding(.vertical, NoopMetrics.space1)
        .frame(maxWidth: .infinity)
        .background(StrandPalette.textPrimary.opacity(isPageDay ? 0.08 : 0),
                    in: RoundedRectangle(cornerRadius: NoopMetrics.space2, style: .continuous))
    }

    private func figure(_ value: Double?) -> some View {
        Text(value.map { PerformanceFormat.compact(id, $0) } ?? "—")
            .font(StrandFont.footnote).monospacedDigit().lineLimit(1).minimumScaleFactor(0.6)
            .foregroundStyle(value == nil ? StrandPalette.textTertiary : StrandPalette.textPrimary)
    }

    private func bar(_ day: WeekChartData.Day, size: CGSize) -> some View {
        // The tallest bar leaves room for its own figure.
        let room = max(0, size.height - figureHeight - NoopMetrics.space2)
        return VStack(spacing: NoopMetrics.spaceHalf) {
            Spacer(minLength: 0)
            figure(day.total)
            if let total = day.total, total > 0 {
                let colors = colors(total)
                VStack(spacing: NoopMetrics.spaceHalf) {
                    ForEach(day.parts.indices.reversed(), id: \.self) { part in
                        if day.parts[part] > 0 {
                            RoundedRectangle(cornerRadius: 2, style: .continuous).fill(colors[min(part, colors.count - 1)])
                                .frame(height: max(1, room * CGFloat(data.height(day.parts[part]))))
                        }
                    }
                }
                .frame(width: min(NoopMetrics.space4, size.width / 2))
            }
        }
        .frame(width: size.width, height: size.height)
    }

    /// The point, and the halves of the lines that reach it. A line to a neighbour crosses the border between their two
    /// columns half-way up, so each column draws its own side; a missing neighbour leaves a gap.
    private func point(_ index: Int, size: CGSize) -> some View {
        let values = data.days.map(\.total)
        func height(_ value: Double) -> CGFloat {
            let margin = figureHeight + NoopMetrics.space3          // a figure fits over the highest point and under the lowest
            return margin + max(0, size.height - 2 * margin) * CGFloat(1 - data.height(value))
        }
        return ZStack {
            if let value = values[index] {
                let here = CGPoint(x: size.width / 2, y: height(value))
                let color = colors(value).first ?? StrandPalette.textPrimary
                Path { path in
                    if index > 0, let before = values[index - 1] {
                        path.move(to: CGPoint(x: 0, y: (here.y + height(before)) / 2))
                        path.addLine(to: here)
                    }
                    if index + 1 < values.count, let after = values[index + 1] {
                        path.move(to: here)
                        path.addLine(to: CGPoint(x: size.width, y: (here.y + height(after)) / 2))
                    }
                }
                .stroke(color, lineWidth: PerformanceDesign.chartStroke)
                Circle().fill(color).frame(width: NoopMetrics.space2, height: NoopMetrics.space2).position(here)
                figure(value).frame(width: size.width)
                    .position(x: here.x, y: here.y + (figureHeight / 2 + NoopMetrics.space2) * (data.isLow(index) ? 1 : -1))
            } else {
                figure(nil).position(x: size.width / 2, y: size.height - figureHeight / 2)
            }
        }
    }

    private var spoken: String {
        data.days.map { day in
            day.date.formatted(.dateTime.weekday(.wide).day().locale(AppClock.activeLocale)) + " "
                + (day.total.map { PerformanceFormat.compact(id, $0) } ?? String(localized: "No measurement"))
        }.joined(separator: ", ")
    }
}
#endif
