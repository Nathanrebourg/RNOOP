import XCTest
import StrandAnalytics
@testable import Strand

/// A figure is written the way the app's language writes it, wherever it was made.
final class LocalizedFiguresTests: XCTestCase {
    private let french = Locale(identifier: "fr_FR"), english = Locale(identifier: "en_US")

    func testADecimalFollowsTheLanguage() {
        XCTAssertEqual([14.5, 0, 9.96, 20.04].map { UnitFormatter.decimal($0, locale: french) }, ["14,5", "0,0", "10,0", "20,0"])
        XCTAssertEqual([14.5, 0, 9.96, 20.04].map { UnitFormatter.decimal($0, locale: english) }, ["14.5", "0.0", "10.0", "20.0"])
        XCTAssertEqual(UnitFormatter.decimal(0.25, 2, locale: french), "0,25")
        // 4.25 °C is 7.65 °F: a half, which a localised number style would round to 7.6.
        XCTAssertEqual([french, english].map { UnitFormatter.decimal(4.25 * 1.8, locale: $0) }, ["7,7", "7.7"], "the digits never change")
        XCTAssertEqual(UnitFormatter.decimal(19.6, 0, locale: french), "20", "no decimals, no separator")
    }

    /// The package writes a skin temperature with a point, as its Android twin does.
    func testAFigureAPackageWroteFollowsToo() {
        let change = SkinTempDisplay.format(0.3, fahrenheit: false), absolute = SkinTempDisplay.format(34.1, fahrenheit: true)
        XCTAssertEqual([change, absolute], ["+0.3 Δ°C", "93.4 °F"])
        XCTAssertEqual([change, absolute].map { UnitFormatter.localizedDecimal($0, locale: french) }, ["+0,3 Δ°C", "93,4 °F"])
        XCTAssertEqual([change, absolute].map { UnitFormatter.localizedDecimal($0, locale: english) }, [change, absolute])
    }

    func testAnAgeAndARateCarryTheirUnit() throws {
        let age = try XCTUnwrap(MetricCatalog.metric(key: "fitness_age", source: "my-whoop"))
        XCTAssertEqual(age.format(20.4), "20 " + String(localized: "yrs"))
        let rate = try XCTUnwrap(MetricCatalog.metric(key: "resp_rate", source: "my-whoop"))
        XCTAssertEqual(rate.format(15.24), UnitFormatter.decimal(15.24) + " " + String(localized: "rpm"))
        XCTAssertEqual(rate.displayUnit(system: .metric, temperature: .celsius), String(localized: "rpm"))
    }
}
