import Foundation

enum MetricReadOrigin: Equatable, Sendable { case series, daily, unknown }

/// A presentation-only date anchor. Canonical day keys compare independently of the device time zone.
struct PerformanceContext: Hashable, Identifiable {
    enum Domain: String, CaseIterable, Hashable {
        case today, sleep, recovery, effort, health, activities, trend
    }

    let day: String
    let domain: Domain
    let metric: String?
    let windowDays: Int

    init?(day: String, domain: Domain, metric: String? = nil, windowDays: Int = 7) {
        guard Self.date(day) != nil, (1...400).contains(windowDays) else { return nil }
        self.day = day
        self.domain = domain
        self.metric = metric.map(Self.canonicalMetric)
        self.windowDays = windowDays
    }

    static func canonicalMetric(_ key: String) -> String {
        switch key { case "resp": "resp_rate"; case "skin": "skin_temp"; default: key }
    }

    var id: String { [day, domain.rawValue, metric ?? "", String(windowDays)].joined(separator: "|") }
    var lowerBound: String { shiftedDay(by: 1 - windowDays) }

    func contains(_ candidate: String) -> Bool {
        candidate >= lowerBound && candidate <= day && Self.date(candidate) != nil
    }

    func shiftedDay(by offset: Int) -> String {
        guard let start = Self.date(day), let shifted = Self.utcCalendar.date(byAdding: .day, value: offset, to: start) else { return day }
        return Self.dayKey(shifted)
    }

    /// A screen context does not grant consent. Callers must pass the current consent at send time.
    func coachEnvelope(measurements: String, dataConsent: Bool) -> String {
        let heading = "SELECTED SCREEN: \(domain.rawValue); selected day: \(day); metric: \(metric ?? domain.rawValue); window: \(lowerBound)...\(day)."
        let instructions = "Discuss this selected historical context, not today's measurements. Missing values mean unavailable, not zero. Do not infer unavailable contributions or clinical conclusions."
        return [heading, instructions, dataConsent ? measurements : "Wearable measurements withheld: data consent is off."].joined(separator: "\n\n")
    }

    static func finite(_ value: Double?) -> Double? {
        guard let value, value.isFinite else { return nil }
        return value
    }

    /// Imported metric-series values are percentages; WHOOP daily columns normally hold fractions.
    static func sleepEfficiencyPercent(_ raw: Double?, origin: MetricReadOrigin = .daily,
                                       source: String? = nil) -> Double? {
        guard let raw = finite(raw), (0...100).contains(raw) else { return nil }
        let percentDailySources = ["xiaomi-band", "oura-import", "fitbit-import", "garmin-import"]
        if origin == .series || (source.map { percentDailySources.contains($0) } ?? false) { return raw }
        return raw <= 1 ? raw * 100 : raw
    }

    static func mean(_ values: [Double?]) -> Double? {
        let observed = values.compactMap(finite)
        guard !observed.isEmpty else { return nil }
        return finite(observed.reduce(0, +) / Double(observed.count))
    }

    private static let utcCalendar: Calendar = {
        var value = Calendar(identifier: .gregorian)
        value.timeZone = TimeZone(secondsFromGMT: 0)!
        return value
    }()

    /// Pure ASCII "yyyy-MM-dd" component parser: thread-safe and avoids allocating a DateFormatter per call.
    static func parseDayComponents(_ key: String) -> (year: Int, month: Int, day: Int)? {
        let bytes = Array(key.utf8)
        guard bytes.count == 10, bytes[4] == 45, bytes[7] == 45 else { return nil }
        func digit(_ b: UInt8) -> Int? { b >= 48 && b <= 57 ? Int(b - 48) : nil }
        guard let y0 = digit(bytes[0]), let y1 = digit(bytes[1]), let y2 = digit(bytes[2]), let y3 = digit(bytes[3]),
              let m0 = digit(bytes[5]), let m1 = digit(bytes[6]),
              let d0 = digit(bytes[8]), let d1 = digit(bytes[9]) else { return nil }
        let year = y0 * 1000 + y1 * 100 + y2 * 10 + y3
        let month = m0 * 10 + m1
        let day = d0 * 10 + d1
        guard year >= 1, (1...12).contains(month), (1...31).contains(day) else { return nil }
        var comps = DateComponents()
        comps.calendar = utcCalendar
        comps.timeZone = utcCalendar.timeZone
        comps.year = year
        comps.month = month
        comps.day = day
        guard comps.isValidDate else { return nil }
        return (year, month, day)
    }

    static func dayKey(_ date: Date) -> String {
        let c = utcCalendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", c.year ?? 0, c.month ?? 0, c.day ?? 0)
    }

    static func date(_ key: String) -> Date? {
        guard let c = parseDayComponents(key) else { return nil }
        var comps = DateComponents()
        comps.calendar = utcCalendar
        comps.timeZone = utcCalendar.timeZone
        comps.year = c.year
        comps.month = c.month
        comps.day = c.day
        return utcCalendar.date(from: comps)
    }
}
