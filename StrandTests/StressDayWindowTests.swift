import XCTest
import WhoopProtocol
import WhoopStore
@testable import Strand

/// Home's day turns at 04:00. Its stress window used to restart at midnight, so the evening's curve vanished.
@MainActor
final class StressDayWindowTests: XCTestCase {
    private let calendar = Calendar.current
    private var start: Date { calendar.date(from: DateComponents(year: 2026, month: 12, day: 30))! }

    private func repository() async throws -> Repository {
        let store = try await WhoopStore.inMemory()
        let first = Int(start.timeIntervalSince1970)
        var streams = Streams()
        streams.hr = (0..<(30 * 3_600)).map { second in
            let hour = second / 3_600
            return HRSample(ts: first + second, bpm: hour < 7 ? 52 : 68 + (hour * 13) % 29)
        }
        _ = try await store.insert(streams, deviceId: Repository.whoopSource)
        let repo = Repository(deviceId: Repository.whoopSource)
        repo.setStoreForTesting(store)
        await repo.refresh()
        StressDayCurve.resetForTest()
        return repo
    }

    private func levels(_ repo: Repository, hoursIn hours: Double) async -> [Double] {
        let now = start.addingTimeInterval(hours * 3_600)
        let result = await StressDayCurve.today(repo: repo, now: now, dayStart: Repository.logicalDayStart(now))
        return result?.result.fullDayTimeline.compactMap { $0.level ?? $0.unmaskedLevel } ?? []
    }

    func testTheCurveStaysUntilTheDayTurns() async throws {
        let repo = try await repository()
        let evening = await levels(repo, hoursIn: 23.99)
        XCTAssertGreaterThan(evening.count, 40)
        for hours in [24.1, 24.5, 26, 27.9] {
            let night = await levels(repo, hoursIn: hours)
            XCTAssertEqual(night, evening, "\(hours) h after the day began")
        }
    }

    func testAnUnspecifiedDayStillStartsAtMidnight() async throws {
        let repo = try await repository()
        let widget = await StressDayCurve.today(repo: repo, now: start.addingTimeInterval(24.5 * 3_600))
        XCTAssertEqual(widget?.day, StressDayCurve.localDayNumber(start.addingTimeInterval(24.5 * 3_600)))
        XCTAssertEqual(widget?.result.fullDayTimeline.compactMap(\.level).count ?? 0, 0)
    }
}
