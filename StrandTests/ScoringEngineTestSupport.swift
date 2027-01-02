import Foundation
import StrandAnalytics
import WhoopStore
@testable import Strand

/// Clears what the scoring engine keeps in `UserDefaults` for the length of `body`, then puts it back.
/// The defaults are shared with every other test in the target, and with the app on a developer's Mac.
@MainActor
func withCleanScoringDefaults(_ body: () async throws -> Void) async throws {
    let defaults = UserDefaults.standard
    let keys = [
        "profile.dateOfBirth", "profile.age", "profile.sex", "profile.weightKg",
        "profile.heightCm", "profile.waistCm", "profile.hrMaxOverride", "profile.stepTicksPerStep",
        "profile.stepsCalibrationCoefficient", "profile.stepsCalibrationSampleDays",
        "profile.stepsCalibrationConfidence", "profile.stepsCalibrationManual",
        "profile.stepsManualCoefficient", "profile.stepsHasBankedMotion",
        "noop.analyzeWatermark", "analyzeRecent.stepsMotionCache.v1",
        "noop.hrvBaselineEpoch", "noop.recoveryBaselineEpoch", UnitPrefs.hrvWindowKey,
        RescoreBackgroundScheduler.owedKey, RescoreBackgroundScheduler.owedTokenKey,
        RescoreBackgroundScheduler.owedAfterCompletedPassKey, RescoreBackgroundScheduler.lastAttemptStartedAtKey,
        RescoreBackgroundScheduler.lastPassSecondsKey, DayCycleMode.storageKey,
        PuffinExperiment.experimentalSleepV2Key, PuffinExperiment.motionAwareWakeKey,
    ]
    let saved = keys.map { ($0, defaults.object(forKey: $0)) }
    defer {
        for (key, value) in saved {
            if let value { defaults.set(value, forKey: key) } else { defaults.removeObject(forKey: key) }
        }
    }
    for key in keys { defaults.removeObject(forKey: key) }
    defaults.set(DayCycleMode.midnight.rawValue, forKey: DayCycleMode.storageKey)
    defaults.set(true, forKey: PuffinExperiment.experimentalSleepV2Key)
    defaults.set(false, forKey: PuffinExperiment.motionAwareWakeKey)
    try await body()
}

extension IntelligenceEngine {
    /// Waits until no pass is running and no queued one is about to start.
    func waitUntilIdleForTest() async throws {
        for _ in 0..<50 {
            await Task.yield()
            while computing { try await Task.sleep(nanoseconds: 2_000_000) }
        }
    }
}
