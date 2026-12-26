#if os(iOS)
import Foundation
import StrandAnalytics
import WhoopStore

/// Stress curve for the home card, on a real clock axis (00:00 → now).
/// Real HR/HRV stress estimates are drawn continuously across the whole day, including through the
/// sleep band. Hours the engine masks because you were moving use `unmaskedLevel`. Sleep is shown as
/// a band behind the curve and is excluded from the Low / Medium / High totals.
/// The line is split into runs coloured by band, so the colours match the Low / Medium / High thresholds.
struct DayStressSeries: Equatable {
    struct Point: Identifiable, Equatable {
        let date: Date
        let level: Double
        let segment: Int
        var id: Date { date }
    }
    struct Span: Identifiable, Equatable {
        enum Kind { case sleep, workout, detected }
        let start: Date
        let end: Date
        let kind: Kind
        let symbol: String
        var id: String { "\(kind)-\(start.timeIntervalSince1970)" }
    }

    let points: [Point]
    /// Points regrouped into same-band runs (each run repeats the previous point so the line stays joined).
    struct RunPoint: Identifiable, Equatable {
        let date: Date
        let level: Double
        let run: Int
        let band: StressBand
        var id: String { "\(run)-\(date.timeIntervalSince1970)" }
    }
    let runs: [RunPoint]
    let bands: [Span]
    let dayStart: Date
    /// Time the series was built: the chart's right edge (not a fresh Date() on every redraw).
    let now: Date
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
        let sleepRanges = bands.filter { $0.kind == .sleep }.map { ($0.start.timeIntervalSince1970, $0.end.timeIntervalSince1970) }
        func inSleep(_ t: Double) -> Bool { sleepRanges.contains { t >= $0.0 && t <= $0.1 } }

        var raw: [(ts: Double, level: Double, sleep: Bool)] = []
        for p in timeline.sorted(by: { $0.startTs < $1.startTs }) {
            guard let level = p.level ?? p.unmaskedLevel, level.isFinite else { continue }
            let centre = Double(p.startTs) + 1_800
            guard centre >= from, centre <= to else { continue }
            raw.append((centre, level, inSleep(centre)))
        }

        var points: [Point] = []
        var segment = 0
        var previous: Double?
        var low = 0, medium = 0, high = 0
        for item in raw {
            if let previous, item.ts - previous > Double(breakSeconds) { segment += 1 }
            previous = item.ts
            points.append(Point(date: Date(timeIntervalSince1970: item.ts), level: item.level, segment: segment))
            // Sleep points are drawn on the curve, but excluded from the waking Low / Medium / High totals.
            guard !item.sleep else { continue }
            switch StressBand(score: item.level) {
            case .low: low += step / 60
            case .medium: medium += step / 60
            case .high: high += step / 60
            }
        }
        var runs: [RunPoint] = []
        var run = 0
        var last: Point?
        for point in points {
            let band = StressBand(score: point.level)
            if let last {
                let lastBand = StressBand(score: last.level)
                if last.segment != point.segment { run += 1 }
                else if lastBand != band {
                    run += 1
                    // Joint: start the new run on the previous point, drawn in the new band's colour.
                    runs.append(RunPoint(date: last.date, level: last.level, run: run, band: band))
                }
            }
            runs.append(RunPoint(date: point.date, level: point.level, run: run, band: band))
            last = point
        }
        return DayStressSeries(points: points, runs: runs, bands: bands, dayStart: dayStart, now: now, lowMinutes: low, mediumMinutes: medium, highMinutes: high)
    }
}
#endif
