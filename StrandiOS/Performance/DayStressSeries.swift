#if os(iOS)
import Foundation
import StrandAnalytics
import WhoopStore

/// Stress curve for the home card, on a real clock axis (00:00 → now).
/// Only waking-hour estimates (HR + HRV) are drawn. Sleep and real activities (the same spans as
/// « Ma journée » and Today's Activities) are shown as bands: the curve never enters a band, and their
/// hours are not part of the Low / Medium / High totals.
struct DayStressSeries {
    struct Point: Identifiable {
        let date: Date
        let level: Double
        let segment: Int
        var id: Date { date }
    }
    struct Span: Identifiable {
        enum Kind { case sleep, workout, detected }
        let start: Date
        let end: Date
        let kind: Kind
        let symbol: String
        var id: String { "\(kind)-\(start.timeIntervalSince1970)" }
    }

    let points: [Point]
    let bands: [Span]
    let lowMinutes: Int
    let mediumMinutes: Int
    let highMinutes: Int

    var isEmpty: Bool { points.isEmpty && bands.isEmpty }
    var totalMinutes: Int { lowMinutes + mediumMinutes + highMinutes }

    /// A point further than this from the previous one starts a new segment (a real gap: the engine
    /// withheld an estimate while you were moving, or there was no data).
    static let breakSeconds = 2_700

    static func build(timeline: [DaytimeStress.HourPoint], bands: [Span], dayStart: Date, now: Date) -> DayStressSeries {
        let from = dayStart.timeIntervalSince1970
        let to = now.timeIntervalSince1970
        let step = DaytimeStress.timelineStepSeconds
        let ranges = bands.map { ($0.start.timeIntervalSince1970, $0.end.timeIntervalSince1970) }
        func inBand(_ t: Double) -> Bool { ranges.contains { t >= $0.0 && t <= $0.1 } }
        func bandBetween(_ a: Double, _ b: Double) -> Bool { ranges.contains { $0.0 < b && $0.1 > a } }

        var raw: [(ts: Double, level: Double)] = []
        for p in timeline.sorted(by: { $0.startTs < $1.startTs }) {
            guard let level = p.level else { continue }
            let centre = Double(p.startTs) + 1_800
            guard centre >= from, centre <= to, !inBand(centre) else { continue }
            raw.append((centre, level))
        }

        var points: [Point] = []
        var segment = 0
        var previous: Double?
        var low = 0, medium = 0, high = 0
        for item in raw {
            if let previous, item.ts - previous > Double(breakSeconds) || bandBetween(previous, item.ts) { segment += 1 }
            previous = item.ts
            points.append(Point(date: Date(timeIntervalSince1970: item.ts), level: item.level, segment: segment))
            switch StressBand(score: item.level) {
            case .low: low += step / 60
            case .medium: medium += step / 60
            case .high: high += step / 60
            }
        }
        return DayStressSeries(points: points, bands: bands, lowMinutes: low, mediumMinutes: medium, highMinutes: high)
    }
}
#endif
