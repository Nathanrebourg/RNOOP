import Foundation
import Combine
import WhoopStore
import StrandAnalytics

/// Read-only presentation snapshot. Every resolved point keeps its actual provider and day.
struct PerformanceSnapshot {
    let context: PerformanceContext
    var daily: DailyMetric?
    var series: [String: [ResolvedMetricPoint]] = [:]
    var workouts: [WorkoutRow] = []
    var night: Night?
    var sleepSessions: [CachedSleepSession] = []
    var sleepWeek: [SleepScheduleDay] = []
    /// Tonight's need, nil until enough nights are recorded. Not `sleep_need_min`, which is the need of the night
    /// that ENDED on this day.
    var tonightNeed: TonightSleepNeed?
    var vitals: [BodyVitalReading] = []
    var stress: Double?
    var hadReadErrors = false
    /// Mean of the 30 days BEFORE the snapshot day (real stored points only, at least 4 days).
    var baselines: [String: Double] = [:]
    /// Worked out once when a trend is captured, so redrawing the page does not recompute it.
    var trendSummary: TrendSummary? = nil

    func value(_ key: String) -> Double? {
        PerformanceContext.finite(series[key]?.first(where: { $0.day == context.day })?.value)
    }

    /// Latest real point strictly before the snapshot day (within the loaded window). Used only to
    /// carry a labelled prior score on Today while the current cycle is not scored yet, never as today's value.
    func latestPrior(_ key: String) -> ResolvedMetricPoint? {
        series[key]?.last(where: { $0.day < context.day && PerformanceContext.finite($0.value) != nil })
    }

    func source(_ key: String) -> String? {
        series[key]?.first(where: { $0.day == context.day })?.source
    }

    var availableVitals: [BodyVitalReading] {
        vitals.filter { $0.day == context.day && PerformanceContext.finite($0.value) != nil }
    }
    var personalVitals: [BodyVitalReading] {
        availableVitals.filter { $0.banding.basis == .personal }
    }
    var inPersonalRange: Int { personalVitals.filter { $0.banding.band == .inRange }.count }

    var hasAnyData: Bool {
        daily != nil || series.values.contains { $0.contains { $0.day == context.day } } || !workouts.isEmpty
    }

    /// A capture depends on the date, window and metric, but not on the screen that displays it.
    func forContext(_ newContext: PerformanceContext) -> PerformanceSnapshot {
        var copy = PerformanceSnapshot(context: newContext, daily: daily, series: series, workouts: workouts,
                            night: night, sleepSessions: sleepSessions, sleepWeek: sleepWeek,
                            tonightNeed: tonightNeed, vitals: vitals, stress: stress, hadReadErrors: hadReadErrors,
                            baselines: baselines)
        if let trendSummary {
            copy.trendSummary = newContext == context ? trendSummary
                : TrendSummary.build(readings: series[newContext.metric ?? "hrv"] ?? [], context: newContext)
        }
        return copy
    }
}

/// An in-memory, repository-scoped cache: views can share one day without sharing another device's data.
@MainActor
final class PerformanceSnapshotCache: ObservableObject {
    typealias Loader = @MainActor (Repository, PerformanceContext, PerformanceSnapshotModel.Scope) async -> PerformanceSnapshot
    /// Separate from Repository.objectWillChange, so a no-op refresh does not redraw unrelated screens.
    @Published private(set) var revision = 0
    /// When the captures were last dropped. Not @Published: only `Repository.refresh` reads it.
    private(set) var lastInvalidation: Date?

    private struct Key: Hashable {
        let day: String
        let windowDays: Int
        let metric: String?
        let isTrend: Bool
        let device: String
        let revision: Int
        let units: String
        let temperature: String
        let skin: String

        @MainActor init(repo: Repository, context: PerformanceContext, cacheRevision: Int) {
            day = context.day
            windowDays = context.windowDays
            metric = context.metric
            isTrend = context.domain == .trend
            device = repo.deviceId
            revision = cacheRevision
            let defaults = UserDefaults.standard
            units = defaults.string(forKey: UnitPrefs.systemKey) ?? ""
            temperature = defaults.string(forKey: UnitPrefs.temperatureKey) ?? ""
            skin = defaults.string(forKey: UnitPrefs.skinTempDisplayKey) ?? ""
        }
    }

    private final class Flight {
        let id = UUID()
        let task: Task<PerformanceSnapshot, Never>
        var readers = Set<UUID>()
        init(task: Task<PerformanceSnapshot, Never>) { self.task = task }
    }

    private var snapshots: [Key: PerformanceSnapshot] = [:]
    private var inFlight: [Key: Flight] = [:]
    private var order: [Key] = []
    private let capacity = 8
    private let loader: Loader

    init(loader: @escaping Loader = { repo, context, scope in
        await PerformanceSnapshotModel.capture(repo: repo, context: context, scope: scope)
    }) {
        self.loader = loader
    }

    func invalidate() {
        snapshots.removeAll()
        order.removeAll()
        for flight in inFlight.values { flight.task.cancel() }
        inFlight.removeAll()
        lastInvalidation = Date()
        revision &+= 1
    }

    func value(repo: Repository, context: PerformanceContext) async -> PerformanceSnapshot {
        while true {
            let key = Key(repo: repo, context: context, cacheRevision: revision)
            if let cached = snapshots[key] {
                touch(key)
                return cached.forContext(context)
            }
            // Concurrent screens share the work, but an abandoned read must stop when its last reader leaves.
            let flight: Flight
            if let running = inFlight[key] {
                flight = running
            } else {
                let scope: PerformanceSnapshotModel.Scope = context.domain == .trend ? .trend : .full
                flight = Flight(task: Task { await loader(repo, context, scope) })
                inFlight[key] = flight
            }
            let reader = UUID()
            flight.readers.insert(reader)
            let flightID = flight.id
            let result = await withTaskCancellationHandler {
                await flight.task.value
            } onCancel: {
                Task { @MainActor [weak self] in
                    self?.release(key: key, flightID: flightID, reader: reader, cancelIfEmpty: true)
                }
            }
            release(key: key, flightID: flightID, reader: reader, cancelIfEmpty: false)
            if Task.isCancelled { return result.forContext(context) }
            // Do not publish a capture invalidated during its read; retry for the new revision.
            if key != Key(repo: repo, context: context, cacheRevision: revision) {
                continue
            }
            if flight.task.isCancelled { continue }
            if !result.hadReadErrors {
                snapshots[key] = result
                touch(key)
                while order.count > capacity { snapshots.removeValue(forKey: order.removeFirst()) }
            }
            return result.forContext(context)
        }
    }

    /// The capture already held for this context, without waiting; nil when it still has to be made.
    func cached(repo: Repository, context: PerformanceContext) -> PerformanceSnapshot? {
        snapshots[Key(repo: repo, context: context, cacheRevision: revision)]?.forContext(context)
    }

    private func release(key: Key, flightID: UUID, reader: UUID, cancelIfEmpty: Bool) {
        guard let flight = inFlight[key], flight.id == flightID, flight.readers.remove(reader) != nil else { return }
        if flight.readers.isEmpty {
            inFlight[key] = nil
            if cancelIfEmpty { flight.task.cancel() }
        }
    }

    private func touch(_ key: Key) {
        order.removeAll { $0 == key }
        order.append(key)
    }
}

@MainActor
final class PerformanceSnapshotModel: ObservableObject {
    enum Scope { case full, trend }
    @Published private(set) var snapshot: PerformanceSnapshot?
    /// Not @Published: no view reads `loading`, and toggling it used to invalidate the whole Home scroll view twice per reload.
    private(set) var loading = false
    private var generation = 0
    private var loadedDevice: String?
    private var loadedPreferences: [String]?

    func load(repo: Repository, context: PerformanceContext) async {
        generation += 1
        let token = generation
        loading = true
        // Keep the same screen visible during a refresh, but never show another date or device.
        if snapshot?.context != context || loadedDevice != repo.deviceId || loadedPreferences != Self.displayPreferences {
            snapshot = nil
        }
        let device = repo.deviceId
        let value = await repo.performanceSnapshotCache.value(repo: repo, context: context)
        guard generation == token, !Task.isCancelled else { return }
        guard device == repo.deviceId else { loading = false; return }
        snapshot = value
        loadedDevice = device
        loadedPreferences = Self.displayPreferences
        loading = false
    }

    private static var displayPreferences: [String] {
        let defaults = UserDefaults.standard
        return [UnitPrefs.systemKey, UnitPrefs.temperatureKey, UnitPrefs.skinTempDisplayKey]
            .map { defaults.string(forKey: $0) ?? "" }
    }

    static let keys = ["sleep_performance", "sleep_consistency", "sleep_need_min", "sleep_debt_min",
                       "sleep_total_min", "sleep_efficiency", "hours_vs_needed_pct", "recovery", "strain",
                       "hrv", "rhr", "resp_rate", "steps", "steps_est", "hr_zones13_min",
                       "hr_zones45_min", "strength_min", "stress", "skin_temp", "spo2", "active_kcal",
                       "fitness_age", "body_age", "vitality", "vo2max", "vo2max_est"]

    static let baselineKeys = ["hrv", "rhr", "resp_rate", "sleep_performance", "recovery", "strain",
                               "sleep_total_min", "sleep_efficiency", "sleep_consistency", "hours_vs_needed_pct",
                               "steps_est", "hr_zones13_min", "hr_zones45_min", "strength_min"]

    static func capture(repo: Repository, context: PerformanceContext, scope: Scope = .full) async -> PerformanceSnapshot {
        var result = await captureData(repo: repo, context: context, scope: scope)
        if scope == .trend, !Task.isCancelled {
            result.trendSummary = TrendSummary.build(readings: result.series[context.metric ?? "hrv"] ?? [], context: context)
        }
        return result
    }

    private static func captureData(repo: Repository, context: PerformanceContext, scope: Scope) async -> PerformanceSnapshot {
        var result = PerformanceSnapshot(context: context)
        result.daily = repo.days.first { $0.day == context.day }
        var requestedKeys = scope == .trend ? [context.metric ?? "hrv"]
            : keys + (context.metric.map { keys.contains($0) ? [] : [$0] } ?? [])
        if scope == .full || context.metric == "sleep_restorative_min" {
            requestedKeys.removeAll { $0 == "sleep_restorative_min" }
            for stageKey in ["sleep_deep_min", "sleep_rem_min"] where !requestedKeys.contains(stageKey) {
                requestedKeys.append(stageKey)
            }
        }
        // Share one store bulk read for each distinct window, then retain the per-key resolver output.
        let groupedKeys = Dictionary(grouping: requestedKeys) { key in
            scope == .trend ? TrendSummary.firstDay(for: context)
                : (key == "vo2max" || key == "vo2max_est") ? "0000-01-01" : context.lowerBound
        }
        for (from, keys) in groupedKeys {
            if Task.isCancelled { return result }
            let resolvedByKey = await repo.resolvedSeries(keys: keys, source: Repository.whoopSource,
                                                          from: from, to: context.day)
            for key in keys {
                guard let resolved = resolvedByKey[key] else { continue }
                result.hadReadErrors = result.hadReadErrors || resolved.hadReadErrors
                result.series[key] = resolved.points.compactMap { point in
                    guard point.day >= from, point.day <= context.day,
                          let value = displayValue(point.value, key: key, origin: point.origin,
                                                   source: point.source) else { return nil }
                    return ResolvedMetricPoint(day: point.day, value: value, source: point.source,
                                               sourceKey: point.sourceKey, origin: point.origin)
                }
            }
        }
        if scope == .trend, let metric = context.metric, ownMetrics.contains(metric) {
            result.series.merge(await ownSeries([metric], from: TrendSummary.firstDay(for: context), to: context.day,
                                                repo: repo)) { _, filled in filled }
        }
        if scope == .full || context.metric == "sleep_restorative_min" {
            let deepByDay = Dictionary(uniqueKeysWithValues: (result.series["sleep_deep_min"] ?? []).map { ($0.day, $0) })
            let remByDay = Dictionary(uniqueKeysWithValues: (result.series["sleep_rem_min"] ?? []).map { ($0.day, $0) })
            result.series["sleep_restorative_min"] = deepByDay.keys.sorted().compactMap { day in
                guard let deep = deepByDay[day], let rem = remByDay[day],
                      deep.value.isFinite, rem.value.isFinite,
                      let total = PerformanceContext.finite(deep.value + rem.value) else { return nil }
                return ResolvedMetricPoint(day: day, value: total,
                    source: deep.source == rem.source ? deep.source : Repository.whoopSource,
                    sourceKey: "sleep_deep_min+sleep_rem_min", origin: .series)
            }
        }
        if scope == .full {
            // WHOOP compares each measurement with the last 30 days. Only real stored points count.
            let baselineFrom = context.shiftedDay(by: -30)
            let baselineTo = context.shiftedDay(by: -1)
            let baselines = await repo.resolvedSeries(keys: baselineKeys, source: Repository.whoopSource,
                                                      from: baselineFrom, to: baselineTo)
            for key in baselineKeys {
                if Task.isCancelled { return result }
                guard let resolved = baselines[key] else { continue }
                let values = resolved.points.compactMap { point -> Double? in
                    guard point.day >= baselineFrom, point.day <= baselineTo else { return nil }
                    return displayValue(point.value, key: key, origin: point.origin, source: point.source)
                }
                if values.count >= 4 { result.baselines[key] = values.reduce(0, +) / Double(values.count) }
            }
            // Apple steps and VO₂ are not WHOOP-compatible candidates in the generic resolver.
            // For oxygen, keep imported readings separate from any computed candidate.
            let appleByWindow = [context.lowerBound: ["steps", "spo2"], "0000-01-01": ["vo2max"]]
            var appleResolved: [String: MetricSeriesResolution] = [:]
            for (from, keys) in appleByWindow {
                appleResolved.merge(await repo.resolvedSeries(keys: keys, source: Repository.appleHealthSource,
                                                              from: from, to: context.day)) { current, _ in current }
            }
            for key in ["steps", "vo2max", "spo2"] {
                let from = key == "vo2max" ? "0000-01-01" : context.lowerBound
                let apple = appleResolved[key] ?? MetricSeriesResolution(requestedSource: Repository.appleHealthSource,
                    candidates: [], points: [], hadReadErrors: false)
                result.hadReadErrors = result.hadReadErrors || apple.hadReadErrors
                let primary = result.series[key] ?? []
                if key == "spo2" {
                    let imported = primary.filter { PerformanceHomeData.importedOxygen([$0], on: $0.day) != nil }
                    let appleImported = apple.points.filter { PerformanceHomeData.importedOxygen([$0], on: $0.day) != nil }
                    result.series["spo2_imported"] = PerformanceHomeData.merged(imported, fallback: appleImported,
                                                                                  from: from, through: context.day)
                } else {
                    result.series[key] = PerformanceHomeData.merged(primary, fallback: apple.points,
                                                                    from: from, through: context.day)
                }
            }
            if let store = await repo.storeHandle() {
                do {
                    // Older imports can have daily aggregates without a corresponding metric series.
                    let rows = try await store.appleDaily(deviceId: Repository.appleHealthSource,
                                                          from: "0000-01-01", to: context.day)
                    for key in ["steps", "active_kcal", "vo2max"] {
                        let points = rows.compactMap { row -> ResolvedMetricPoint? in
                            let value: Double?
                            switch key {
                            case "steps": value = row.steps.map(Double.init)
                            case "active_kcal": value = row.activeKcal
                            default: value = row.vo2max
                            }
                            guard let value else { return nil }
                            return ResolvedMetricPoint(day: row.day, value: value, source: Repository.appleHealthSource,
                                                       sourceKey: key, origin: .daily)
                        }
                        let from = key == "vo2max" ? "0000-01-01" : context.lowerBound
                        result.series[key] = PerformanceHomeData.merged(result.series[key] ?? [], fallback: points,
                                                                          from: from, through: context.day)
                    }
                } catch { result.hadReadErrors = true }
            } else { result.hadReadErrors = true }
        }
        if Task.isCancelled { return result }
        let historicalDays = repo.days.filter { $0.day <= context.day }
        if scope == .full || context.metric == "stress" {
            let storedStress = (result.series["stress"] ?? []).map { (day: $0.day, value: $0.value) }
            // StressModel may carry a previous signal; only call it when this exact day is scorable.
            let stressModel = StressModel(days: historicalDays, stored: storedStress)
            if let stored = result.value("stress") {
                result.stress = min(3, max(0, stored))
            } else if result.daily?.avgHrv != nil || result.daily?.restingHr != nil {
                result.stress = stressModel?.score
            }
            var stressPoints = Dictionary(uniqueKeysWithValues: (result.series["stress"] ?? []).map { ($0.day, $0) })
            if let lower = PerformanceContext.date(context.lowerBound), let upper = PerformanceContext.date(context.day) {
                for point in stressModel?.fullTrend ?? [] where point.date >= lower && point.date < upper.addingTimeInterval(86_400) {
                    let day = PerformanceContext.dayKey(point.date)
                    if context.contains(day), stressPoints[day] == nil {
                        stressPoints[day] = ResolvedMetricPoint(day: day, value: point.value,
                            source: Repository.whoopSource + "-noop", sourceKey: "stress")
                    }
                }
            }
            result.series["stress"] = stressPoints.values.sorted { $0.day < $1.day }
        }
        if Task.isCancelled { return result }
        var nightlyVitals: DailyMetric?
        if scope == .full {
            let rows = await repo.workoutRows(around: context.day)
            if Task.isCancelled { return result }
            result.workouts = rows.filter {
                Repository.localDayKey(Date(timeIntervalSince1970: TimeInterval($0.startTs))) == context.day
            }.sorted { $0.startTs < $1.startTs }
            let sessions = await repo.allSleepSessions(days: 4000)
            if Task.isCancelled { return result }
            result.sleepSessions = sessions.filter {
                Repository.localDayKey(Date(timeIntervalSince1970: TimeInterval($0.endTs))) == context.day
            }
            let groups = SleepModel.navDays(navSessions: result.sleepSessions)
            let historicalSessions = sessions.filter { Repository.localDayKey(Date(timeIntervalSince1970: TimeInterval($0.endTs))) < context.day }
            let offset = TimeZone.current.secondsFromGMT(for: localNoon(context.day) ?? Date())
            let blocks = historicalSessions.compactMap { session -> SleepStageTotals.HistoryBlock? in
                guard session.endTs > session.effectiveStartTs else { return nil }
                let mid = session.effectiveStartTs + (session.endTs - session.effectiveStartTs) / 2
                return .init(start: session.effectiveStartTs, end: session.endTs,
                             dayKey: AnalyticsEngine.dayString(mid, offsetSec: offset))
            }
            let habitual = SleepStageTotals.habitualMidsleepSec(blocks, offsetSec: offset)
            result.night = SleepModel.decodedNight(at: 0, navDays: groups, habitualMidsleepSec: habitual,
                                                  motionByStart: [:])
            if result.night == nil, let main = SleepView.stubDaySession(result.sleepSessions,
                                                                       habitualMidsleepSec: habitual) {
                result.night = Night(session: main, stages: Stages(awake: 0, light: 0, deep: 0, rem: 0),
                                     sourceBlocks: result.sleepSessions, habitualMidsleepSec: habitual)
            }
            if let date = localNoon(context.day) {
                let calendar = Calendar.current
                let dates = (0..<7).reversed().compactMap { calendar.date(byAdding: .day, value: -$0, to: date) }
                if let first = dates.first {
                    let startDay = Repository.localDayKey(first)
                    let recent = sessions.filter {
                        let wakeDay = Repository.localDayKey(Date(timeIntervalSince1970: TimeInterval($0.endTs)))
                        return wakeDay >= startDay && wakeDay <= context.day
                    }
                    let byDay = Dictionary(grouping: recent) {
                        Repository.localDayKey(Date(timeIntervalSince1970: TimeInterval($0.endTs)))
                    }
                    result.sleepWeek = dates.map { date in
                        let group = SleepView.mainNightGroup(byDay[Repository.localDayKey(date)] ?? [],
                                                             habitualMidsleepSec: habitual)
                        return SleepScheduleDay(date: date,
                                                onset: group.isEmpty ? nil : SleepModel.nightOnsetTs(group),
                                                wake: group.last?.endTs)
                    }
                }
            }
            let main = SleepView.mainNightGroup(result.sleepSessions, habitualMidsleepSec: habitual)
            // Re-measuring the night reads hours of raw heart rate, R-R and skin temperature, only to fill what the
            // stored row lacks. A complete row wins over every one of those values, so there is nothing to read.
            if !hasNightVitals(result.daily), let primary = main.max(by: { $0.endTs - $0.effectiveStartTs < $1.endTs - $1.effectiveStartTs }) {
                nightlyVitals = await repo.performanceNightVitals(primary, day: context.day)
            }
            await addDailyMeasurements(to: &result, repo: repo, sessions: sessions)
        }
        if scope == .trend, context.metric != "skin_temp" { return result }
        var sourceRows = repo.vitalMetricRows.filter { $0.metric.day <= context.day }
        if let daily = result.daily {
            sourceRows.append(SourcedDailyMetric(metric: daily, source: .localCache))
        }
        if let nightlyVitals {
            sourceRows.append(SourcedDailyMetric(metric: nightlyVitals, source: .localCache))
            for (key, value) in [("rhr", nightlyVitals.restingHr.map(Double.init)),
                                 ("hrv", nightlyVitals.avgHrv), ("resp_rate", nightlyVitals.respRateBpm)] {
                addFallback(value, key: key, to: &result)
            }
        }
        let preferredSkin = SkinTempDisplay.Kind(rawValue: UserDefaults.standard.string(forKey: UnitPrefs.skinTempDisplayKey) ?? "") ?? .absolute
        let temperature = UnitPrefs.resolveTemperature(system: UnitSystem(rawValue: UserDefaults.standard.string(forKey: UnitPrefs.systemKey) ?? "") ?? .metric,
                                                       override: UserDefaults.standard.string(forKey: UnitPrefs.temperatureKey) ?? "")
        if scope == .full || context.metric == "skin_temp" {
            // Match the explorer's single-scale policy after restricting every input to this window.
            let temperatureDays = historicalDays.filter { context.contains($0.day) }
                + (nightlyVitals.map { row in
                    historicalDays.contains { $0.day == row.day && ($0.skinTempC != nil || $0.skinTempDevC != nil) }
                        ? [] : [row]
                } ?? [])
            let anyAbsolute = temperatureDays.contains { $0.skinTempC != nil || $0.skinTempDevC.map(VitalBands.isAbsoluteSkinTemp) == true }
            let anyDeviation = temperatureDays.contains { $0.skinTempDevC.map { !VitalBands.isAbsoluteSkinTemp($0) } == true }
            let leadsAbsolute = preferredSkin == .absolute ? anyAbsolute : (!anyDeviation && anyAbsolute)
            let sources = skinTempSourceByDay(sourceRows, leadsAbsolute: leadsAbsolute)
            result.series["skin_temp"] = temperatureDays.compactMap { row in
                let value = leadsAbsolute
                    ? row.skinTempC ?? row.skinTempDevC.flatMap { VitalBands.isAbsoluteSkinTemp($0) ? $0 : nil }
                    : row.skinTempDevC.flatMap { !VitalBands.isAbsoluteSkinTemp($0) ? $0 : nil }
                guard let value = PerformanceContext.finite(value) else { return nil }
                return ResolvedMetricPoint(day: row.day, value: value, source: sources[row.day] ?? "local-cache", sourceKey: "skin_temp")
            }.sorted { $0.day < $1.day }
        }
        if scope == .full {
            // The BLE pipeline already banks the nightly deviation; never reinterpret absolute °C as Δ°C.
            var deviations: [String: ResolvedMetricPoint] = [:]
            for row in sourceRows.sorted(by: { $0.source.vitalPriority < $1.source.vitalPriority }) {
                guard context.contains(row.metric.day), deviations[row.metric.day] == nil,
                      let value = PerformanceContext.finite(row.metric.skinTempDevC),
                      !VitalBands.isAbsoluteSkinTemp(value) else { continue }
                let source: String
                switch row.source {
                case .whoopImport: source = Repository.whoopSource
                case .noopComputed: source = Repository.whoopSource + "-noop"
                case .appleHealth: continue
                case .localCache: source = "local-cache"
                }
                deviations[row.metric.day] = ResolvedMetricPoint(day: row.metric.day, value: value,
                                                               source: source, sourceKey: "skin_temp")
            }
            result.series["skin_temp_delta"] = deviations.values.sorted { $0.day < $1.day }
        }
        // Noon in the local calendar avoids a UTC date drifting to the preceding logical day.
        if scope == .full, let localNoon = localNoon(context.day) {
            result.vitals = BodyVitalSigns.readings(sourceRows: sourceRows, temperatureUnit: temperature, now: localNoon, skinTempPreferred: preferredSkin)
                .filter { $0.key != "spo2raw" && $0.key != "spo2" }
        }
        return result
    }

    /// Whether a stored day already carries the four values `performanceNightVitals` can supply.
    static func hasNightVitals(_ daily: DailyMetric?) -> Bool {
        guard let daily, daily.restingHr != nil else { return false }
        return [daily.avgHrv, daily.respRateBpm, daily.skinTempC].allSatisfy { PerformanceContext.finite($0) != nil }
    }

    private static func addFallback(_ value: Double?, key: String,
                                    to result: inout PerformanceSnapshot, replace: Bool = false) {
        guard let value = PerformanceContext.finite(value), replace || result.value(key) == nil else { return }
        let day = result.context.day
        var points = result.series[key] ?? []
        points.removeAll { $0.day == day }
        points.append(ResolvedMetricPoint(day: day, value: value, source: Repository.whoopSource + "-noop",
                                          sourceKey: key, origin: .daily))
        result.series[key] = points.sorted { $0.day < $1.day }
    }

    private static func addDailyMeasurements(to result: inout PerformanceSnapshot, repo: Repository,
                                             sessions: [CachedSleepSession]) async {
        let day = result.context.day
        let total = result.sleepSessions.reduce(0.0) { $0 + SleepView.creditedMinutes($1) }
        if total > 0 {
            addFallback(total, key: "sleep_total_min", to: &result, replace: result.sleepSessions.count > 1
                        || result.sleepSessions.contains { $0.userEdited })
        }
        guard let own = OwnSleepFigures.build(day: day, history: .init(sessions, firstDay: day)) else { return }
        if result.value("sleep_total_min") != nil || own.recordedNights > 0 {
            addFallback(own.needMinutes, key: "sleep_need_min", to: &result)
        }
        if let asleep = result.value("sleep_total_min"), let need = result.value("sleep_need_min"), need > 0 {
            let ratio = asleep / need * 100
            addFallback(ratio, key: "hours_vs_needed_pct", to: &result,
                        replace: result.sleepSessions.count > 1 || result.sleepSessions.contains { $0.userEdited })
            if result.night?.stages.asleep == 0,
               result.sleepSessions.contains(where: { $0.userEdited && $0.stagesJSON == nil }) {
                addFallback(min(100, ratio), key: "sleep_performance", to: &result)
            }
        }
        if own.hasNight { addFallback(own.debtMinutes, key: "sleep_debt_min", to: &result) }
        if own.recordedNights >= AnalyticsEngine.Rest.minNeedNights {
            // The day's own debt when there is one: an imported figure is what the sleep page shows, and the
            // card must not name another.
            let debt = own.hasNight ? result.value("sleep_debt_min") ?? own.debtMinutes : own.debtMinutes
            result.tonightNeed = TonightSleepNeed(baseMinutes: own.baseNeedMinutes, debtMinutes: max(0, debt),
                                                  includesLastNight: own.hasNight)
        }
        addFallback(own.consistency, key: "sleep_consistency", to: &result)
        addFallback(strengthMinutes(on: day, in: WeeklyPlanSummary.strengthMinutesByDay(result.workouts),
                                    worn: result.value("strain") != nil), key: "strength_min", to: &result)
        if (result.value("hr_zones13_min") == nil || result.value("hr_zones45_min") == nil),
           let noon = localNoon(day), let profile = repo.strainProfile,
           let range = Calendar.current.dateInterval(of: .day, for: noon) {
            let start = Int(range.start.timeIntervalSince1970)
            let endExclusive = min(Int(range.end.timeIntervalSince1970), Int(Date().timeIntervalSince1970))
            let end = endExclusive - 1
            guard end >= start else { return }
            // The query is inclusive. One possible sample per integer second covers the full valid day
            // window, including its first and last second, without a broad arbitrary cap.
            let samples = await repo.hrSamples(from: start, to: end, limit: end - start + 1)
            guard samples.contains(where: { $0.ts >= start && $0.ts <= end && (30...220).contains($0.bpm) }) else { return }
            let hrMax = profile.hrMax
            // Filter and integrate off the main actor so the home screen stays smooth.
            let minutes = await Task.detached(priority: .utility) { ZoneHistory.minutes(samples, hrMax: hrMax) }.value
            if let minutes {
                addFallback(minutes.low, key: "hr_zones13_min", to: &result)
                addFallback(minutes.high, key: "hr_zones45_min", to: &result)
            }
        }
    }

    /// Figures a WHOOP import stores and a strap-only install works out from its own nights and workouts.
    static let ownMetrics = OwnSleepFigures.metrics + ["strength_min"]

    /// Stored values first, then NROOP's own for the days that have none but do have the night, or the worn day, they
    /// come from. A day without one stays a gap.
    static func ownSeries(_ keys: [String], from: String, to: String, repo: Repository) async -> [String: [ResolvedMetricPoint]] {
        let stored = await repo.resolvedSeries(keys: keys + ["sleep_total_min", "sleep_need_min", "strain"],
                                               source: Repository.whoopSource, from: from, to: to)
        let known = stored.mapValues { resolution in
            Dictionary(resolution.points.filter { $0.day >= from && $0.day <= to }.map { ($0.day, $0) }) { first, _ in first }
        }
        func value(_ key: String, _ day: String) -> Double? { PerformanceContext.finite(known[key]?[day]?.value) }
        var output = known.filter { keys.contains($0.key) }
        func add(_ number: Double?, _ key: String, _ day: String) {
            guard keys.contains(key), let number = PerformanceContext.finite(number), output[key]?[day] == nil else { return }
            output[key, default: [:]][day] = ResolvedMetricPoint(day: day, value: number, source: Repository.whoopSource + "-noop",
                                                                 sourceKey: key, origin: .daily)
        }
        var days: [String] = [], cursor = PerformanceContext(day: from, domain: .today)
        while let context = cursor, context.day <= to {
            days.append(context.day)
            cursor = PerformanceContext(day: context.shiftedDay(by: 1), domain: .today)
        }
        if keys.contains(where: OwnSleepFigures.metrics.contains) {
            let history = OwnSleepFigures.History(await repo.allSleepSessions(days: 4000), firstDay: from)
            for (index, day) in days.enumerated() where history.hasNight(on: day) {
                if index % 30 == 29 { await Task.yield(); if Task.isCancelled { break } }
                guard let own = OwnSleepFigures.build(day: day, history: history) else { continue }
                let need = value("sleep_need_min", day) ?? own.needMinutes
                let asleep = history.replacesStoredTotal(on: day) ?? value("sleep_total_min", day) ?? history.asleepMinutes(on: day)
                add(need, "sleep_need_min", day)
                add(own.debtMinutes, "sleep_debt_min", day)
                add(own.consistency, "sleep_consistency", day)
                add(need > 0 ? asleep.map { $0 / need * 100 } : nil, "hours_vs_needed_pct", day)
            }
        }
        if keys.contains("strength_min"), let first = localNoon(from), let last = localNoon(to) {
            let rows = await repo.workoutRows(from: Int(first.timeIntervalSince1970) - 43_200, to: Int(last.timeIntervalSince1970) + 43_200,
                                              measuresHeartRate: false)
            let minutes = WeeklyPlanSummary.strengthMinutesByDay(rows)
            for day in days { add(strengthMinutes(on: day, in: minutes, worn: value("strain", day) != nil), "strength_min", day) }
        }
        return output.mapValues { $0.values.sorted { $0.day < $1.day } }
    }

    /// No strength session on a day the strap scored is zero recorded minutes, as WHOOP shows it; an unworn day is unknown.
    private static func strengthMinutes(on day: String, in recorded: [String: Double], worn: Bool) -> Double? {
        recorded[day] ?? (worn ? 0 : nil)
    }

    /// The 30-day averages behind "today vs. last 30 days" for those figures. At least 4 real days, like the others.
    static func ownAverages(_ keys: [String], before day: String, repo: Repository) async -> [String: Double] {
        await ownHistory(keys, day: day, repo: repo).averages
    }

    /// Those averages, which leave `day` out, and the seven days ending on it, from one read.
    static func ownHistory(_ keys: [String], day: String, repo: Repository) async
        -> (averages: [String: Double], week: [String: [ResolvedMetricPoint]]) {
        guard let context = PerformanceContext(day: day, domain: .today) else { return ([:], [:]) }
        let series = await ownSeries(keys, from: context.shiftedDay(by: -30), to: day, repo: repo)
        let averages = series.compactMapValues { points -> Double? in
            let before = points.filter { $0.day < day }
            return before.count >= 4 ? PerformanceContext.mean(before.map(\.value)) : nil
        }
        return (averages, series.mapValues { points in points.filter { context.contains($0.day) } })
    }

    /// Daily efficiency can be stored either as a fraction or an imported percentage.
    static func displayValue(_ raw: Double, key: String, origin: MetricReadOrigin = .daily,
                             source: String? = nil) -> Double? {
        guard raw.isFinite else { return nil }
        guard key == "sleep_efficiency" else { return raw }
        return PerformanceContext.sleepEfficiencyPercent(raw, origin: origin, source: source)
    }

    nonisolated static func localNoon(_ day: String) -> Date? {
        guard let c = PerformanceContext.parseDayComponents(day) else { return nil }
        var comps = DateComponents()
        comps.year = c.year
        comps.month = c.month
        comps.day = c.day
        comps.hour = 12
        comps.minute = 0
        return Calendar(identifier: .gregorian).date(from: comps)
    }

    static func workoutLookbackDays(day: String, now: Date) -> Int {
        guard let selected = localNoon(day) else { return 4000 }
        let elapsedDays = max(0, now.timeIntervalSince(selected) / 86_400)
        guard elapsedDays.isFinite, elapsedDays < 4000 else { return 4000 }
        // Two days of extra history keep near-midnight cross-source deduplication intact.
        return min(4000, max(3, Int(elapsedDays.rounded(.up)) + 3))
    }
}
