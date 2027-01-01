#if os(iOS)
import SwiftUI

/// Loads what the Sleep and Effort pages compare today with and the week they draw, and keeps the past days' zone minutes
/// up to date while Home or Effort is on screen. A modifier of its own, so the page's own modifier chain does not grow.
struct PerformanceHistoryTasks: ViewModifier {
    let repo: Repository
    let domain: PerformanceContext.Domain
    let day: String
    let today: String
    /// The snapshot cache's revision: new scores make new averages.
    let revision: Int
    let refreshSeq: Int
    @Binding var averages: [String: Double]
    /// The seven days ending on `day`, for the figures a WHOOP import stores and a strap-only install does not.
    @Binding var week: [String: [ResolvedMetricPoint]]

    private var keys: [String] {
        switch domain {
        case .sleep: return OwnSleepFigures.metrics
        case .effort: return ["strength_min"]
        default: return []
        }
    }

    func body(content: Content) -> some View {
        content
            .task(id: "own|\(domain.rawValue)|\(repo.deviceId)|\(revision)|\(day)") {
                guard !keys.isEmpty else { return }
                let loaded = await PerformanceSnapshotModel.ownHistory(keys, day: day, repo: repo)
                guard !Task.isCancelled else { return }
                if averages != loaded.averages { averages = loaded.averages }
                if week != loaded.week { week = loaded.week }
            }
            .task(id: "zones|\(domain.rawValue)|\(refreshSeq)") {
                guard domain == .today || domain == .effort else { return }
                try? await Task.sleep(nanoseconds: 2_000_000_000)
                guard !Task.isCancelled else { return }
                if await ZoneHistory.fill(repo: repo, today: today) > 0 { repo.performanceSnapshotCache.invalidate() }
            }
    }
}
#endif
