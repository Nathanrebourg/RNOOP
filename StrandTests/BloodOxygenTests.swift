import XCTest
import WhoopStore
import StrandAnalytics
@testable import Strand

/// The iPhone shows no blood oxygen: no row, no card, no metric to explore. The Mac app keeps what it has, and an
/// imported reading stays in the store on both.
final class BloodOxygenTests: XCTestCase {
    private let shown = BloodOxygen.isShown

    func testThePhoneHidesIt() {
        #if os(iOS)
        XCTAssertFalse(shown)
        #else
        XCTAssertTrue(shown)
        #endif
        XCTAssertEqual(["spo2", "spo2raw", "spo2_candidate"].map(BloodOxygen.allows), Array(repeating: shown, count: 3))
        XCTAssertTrue(BloodOxygen.allows("resp_rate"))
    }

    func testNoMetricToExplore() {
        XCTAssertEqual(MetricCatalog.all.contains { $0.key == "spo2" }, shown)
        XCTAssertEqual(MetricCatalog.inCategory("Charge").contains { $0.key == "spo2" }, shown)
        XCTAssertEqual(MetricCatalog.metric(key: "spo2", source: "xiaomi-band") != nil, shown)
        XCTAssertNotNil(MetricCatalog.metric(key: "hrv", source: "my-whoop"))
    }

    /// A card turned on before, or restored from a backup, does not bring it back, and the editor does not offer it.
    func testNoCard() {
        let saved = DashboardCardPrefs.encode([.hrv, .bloodOxygen, .sleep])
        XCTAssertEqual(DashboardCardPrefs.decodeEnabled(saved), shown ? [.hrv, .bloodOxygen, .sleep] : [.hrv, .sleep])
        XCTAssertEqual(DashboardCardPrefs.decodeEnabled(DashboardCardPrefs.encode([.bloodOxygen])), shown ? [.bloodOxygen] : DashboardCard.defaultSelection)
        XCTAssertEqual(DashboardCard.canonicalOrder.contains(.bloodOxygen), shown)
        XCTAssertEqual(DashboardCard.canonicalOrder.count, DashboardCard.allCases.count - (shown ? 0 : 1))
        XCTAssertEqual(KeyMetric.defaultOrder.contains(.bloodOxygen), shown)
        XCTAssertEqual(KeyMetricPrefs.decodeEnabled("hrv,bloodOxygen,steps"), shown ? [.hrv, .bloodOxygen, .steps] : [.hrv, .steps])
    }

    func testNoVitalSign() {
        let day = DailyMetric(day: "2026-12-20", totalSleepMin: 400, efficiency: 0.9, deepMin: 60, remMin: 90, lightMin: 250, disturbances: nil,
                              restingHr: 52, avgHrv: 58, recovery: 60, strain: 30, exerciseCount: 0, spo2Pct: 97, skinTempDevC: 0.2,
                              respRateBpm: 15.2, spo2Red: 1_000, spo2Ir: 900)
        let keys = BodyVitalSigns.readings(days: [day], today: day, temperatureUnit: .celsius).map(\.key)
        XCTAssertEqual(keys.contains("spo2"), shown)
        XCTAssertEqual(keys.contains("spo2raw"), shown)
        XCTAssertTrue(Set(["resp", "rhr", "hrv", "skin"]).isSubset(of: keys))
    }

    /// A strap's card says the strap gives no percentage. Only where the app would show one does it send the user to
    /// import it.
    func testNoStrapCardPromisesIt() {
        for model in ["WHOOP 5.0", "WHOOP 4.0", "WHOOP"] {
            let strap = PairedDevice(id: "my-whoop", brand: "WHOOP", model: model, sourceKind: .liveBLE, capabilities: [],
                                     status: .active, addedAt: 0, lastSeenAt: 0)
            let footnote = DeviceCapabilityProfile.make(for: strap).footnote
            XCTAssertTrue(footnote.contains("SpO₂"), footnote)
            XCTAssertEqual(footnote.contains("CSV"), shown, footnote)
        }
    }

    func testTheDaysFusedRecordLeavesItOut() {
        let row = DailyMetric(day: "2026-12-20", totalSleepMin: 400, efficiency: nil, deepMin: nil, remMin: nil, lightMin: nil, disturbances: nil,
                              restingHr: 52, avgHrv: nil, recovery: nil, strain: nil, exerciseCount: nil, spo2Pct: 97)
        let record = FusedRecordBuilder.build(day: "2026-12-20", sources: [.init(source: .whoopImport, rows: [row])], preferAbsoluteSkin: true)
        XCTAssertEqual(record.rows.contains { $0.point.metric == "spo2" }, shown)
        XCTAssertTrue(record.rows.contains { $0.point.metric == "rhr" })
    }
}
