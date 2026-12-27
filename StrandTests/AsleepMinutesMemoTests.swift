import XCTest
@testable import Strand

final class AsleepMinutesMemoTests: XCTestCase {
    override func setUp() {
        super.setUp()
        AsleepMinutesMemo.clearForTesting()
    }

    override func tearDown() {
        AsleepMinutesMemo.clearForTesting()
        super.tearDown()
    }

    func testNilJsonReturnsZeroWithoutComputing() {
        var calls = 0
        let v = AsleepMinutesMemo.value(json: nil, effectiveStartTs: 1000) {
            calls += 1
            return 42
        }
        XCTAssertEqual(v, 0)
        XCTAssertEqual(calls, 0)
    }

    func testSameKeyHitsCache() {
        var calls = 0
        let json = #"{"light":120,"deep":60,"rem":90,"awake":15}"#
        let a = AsleepMinutesMemo.value(json: json, effectiveStartTs: 1000) { calls += 1; return 270 }
        let b = AsleepMinutesMemo.value(json: json, effectiveStartTs: 1000) { calls += 1; return 999 }
        XCTAssertEqual(a, 270)
        XCTAssertEqual(b, 270)
        XCTAssertEqual(calls, 1)
    }

    func testEditedBedtimeMissesCache() {
        var calls = 0
        let json = #"[{"start":1000,"end":4600,"stage":"light"}]"#
        let a = AsleepMinutesMemo.value(json: json, effectiveStartTs: 1000) { calls += 1; return 60 }
        let b = AsleepMinutesMemo.value(json: json, effectiveStartTs: 1600) { calls += 1; return 50 }
        XCTAssertEqual(a, 60)
        XCTAssertEqual(b, 50)
        XCTAssertEqual(calls, 2)
    }

    func testEvictionAtCapacityRecomputesCleanly() {
        var calls = 0
        for i in 0..<512 {
            _ = AsleepMinutesMemo.value(json: "j\(i)", effectiveStartTs: i) { calls += 1; return Double(i) }
        }
        XCTAssertEqual(calls, 512)
        let extra = AsleepMinutesMemo.value(json: "j512", effectiveStartTs: 512) { calls += 1; return 512 }
        XCTAssertEqual(extra, 512)
        let recomputed = AsleepMinutesMemo.value(json: "j0", effectiveStartTs: 0) { calls += 1; return 7 }
        XCTAssertEqual(recomputed, 7)
        XCTAssertEqual(calls, 514)
    }
}
