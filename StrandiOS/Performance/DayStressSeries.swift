#if os(iOS)
import Foundation
import StrandAnalytics
import WhoopStore

/// One continuous stress curve for the home card, on a real clock axis (00:00 → now).
/// Waking hours come from the daytime estimate (HR + HRV), the night from NROOP's night estimate
/// (HR above the night's calm floor), so sleep no longer leaves a hole. Hours the engine withholds
/// because you were moving are returned as `exertion` spans, and are not drawn as stress.
struct DayStressSeries {
    struct Point: Identifiable {
        let date: Date
        let level: Double
        let segment: Int
        var id: Date { date }
    }
    struct Span: Identifiable {
        let start: Date
        let end: Date
        var id: Date { start }
    }

    let points: [Point]
    let sleep: [Span]
    let exertion: [Span]
    let lowMinutes: Int
    let mediumMinutes: Int
    let highMinutes: Int

    var isEmpty: Bool { points.isEmpty }
    var totalMinutes: Int { lowMinutes + mediumMinutes + highMinutes }

    /// A point further than this from the previous one starts a new segment (a real gap).
    static let breakSeconds = 5_400

    static func build(timeline: [DaytimeStress.HourPoint], night: (start: Int, end: Int)?,
                      nightHeartRate: [HRBucket], dayStart: Date, now: Date) -> DayStressSeries {
        let from = dayStart.timeIntervalSince1970
        let to = now.timeIntervalSince1970
        var raw: [(ts: Double, level: Double, minutes: Int)] = []
        var exertion: [Span] = []
        var sleep: [Span] = []

        // Daytime: each timeline point is a one-hour window sliding by half an hour.
        let step = DaytimeStress.timelineStepSeconds
        var maskedStart: Double?
        var maskedEnd: Double?
        for p in timeline.sorted(by: { $0.startTs < $1.startTs }) {
            let start = Double(p.startTs)
            if let level = p.level {
                raw.append((start + 1_800, level, step / 60))
            } else if p.maskedForActivity {
                if let end = maskedEnd, start <= end { maskedEnd = max(end, start + 3_600) }
                else {
                    if let s = maskedStart, let e = maskedEnd { exertion.append(Span(start: Date(timeIntervalSince1970: s), end: Date(timeIntervalSince1970: e))) }
                    maskedStart = start; maskedEnd = start + 3_600
                }
            }
        }
        if let s = maskedStart, let e = maskedEnd { exertion.append(Span(start: Date(timeIntervalSince1970: s), end: Date(timeIntervalSince1970: e))) }

        // Night: 5-minute windows of the night's real heart rate.
        if let night {
            let lower = max(Double(night.start), from)
            let upper = min(Double(night.end), to)
            if upper > lower { sleep.append(Span(start: Date(timeIntervalSince1970: lower), end: Date(timeIntervalSince1970: upper))) }
            if let estimate = NightStressEstimate.compute(nightHeartRate) {
                for p in estimate.points {
                    let center = Double(p.ts) + Double(NightStressEstimate.windowSeconds) / 2
                    guard center >= from, center <= to else { continue }
                    raw.append((center, p.level, NightStressEstimate.windowSeconds / 60))
                }
            }
        }

        raw = raw.filter { $0.ts >= from && $0.ts <= to }.sorted { $0.ts < $1.ts }
        var points: [Point] = []
        var segment = 0
        var previous: Double?
        var low = 0, medium = 0, high = 0
        for item in raw {
            if let previous, item.ts - previous > Double(breakSeconds) { segment += 1 }
            previous = item.ts
            points.append(Point(date: Date(timeIntervalSince1970: item.ts), level: item.level, segment: segment))
            switch StressBand(score: item.level) {
            case .low: low += item.minutes
            case .medium: medium += item.minutes
            case .high: high += item.minutes
            }
        }
        // Waking points overlap by half a window (30-minute step on 60-minute windows): the totals
        // above count each point as its step, so they add up to the covered time, not twice.
        return DayStressSeries(points: points, sleep: sleep, exertion: exertion,
                               lowMinutes: low, mediumMinutes: medium, highMinutes: high)
    }
}
#endif
