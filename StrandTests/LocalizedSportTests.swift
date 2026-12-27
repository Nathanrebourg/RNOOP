import XCTest
@testable import Strand

final class LocalizedSportTests: XCTestCase {
    func testSportLocalizationKeyNormalizesCamelCaseAndPunctuation() {
        XCTAssertEqual(WorkoutSource.sportLocalizationKey("Running"), "sport.running")
        XCTAssertEqual(WorkoutSource.sportLocalizationKey("Open-water swim"), "sport.open_water_swim")
        XCTAssertEqual(WorkoutSource.sportLocalizationKey("Hurling/Camogie"), "sport.hurling_camogie")
        XCTAssertEqual(WorkoutSource.sportLocalizationKey("TraditionalStrengthTraining"), "sport.traditional_strength_training")
    }

    func testDisplaySportRemainsStableForFiltersAndStorage() {
        XCTAssertEqual(WorkoutSource.displaySport("Running"), "Running")
        XCTAssertEqual(WorkoutSource.displaySport("Weightlifting"), "Weightlifting")
        XCTAssertEqual(WorkoutSource.displaySport("TraditionalStrengthTraining"), "Traditional Strength Training")
    }

    func testCustomSportFallsBackToDisplayName() {
        XCTAssertEqual(WorkoutSource.localizedSport("CustomBackyardGame"), "Custom Backyard Game")
    }
}
