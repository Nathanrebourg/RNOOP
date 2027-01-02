import XCTest
@testable import Strand

final class RealtimeHoldsTests: XCTestCase {
    func testPreStartThroughWorkoutSwipeAwayArmsOnceAndDisarmsOnce() {
        var holds = RealtimeHolds()
        var arms = 0
        var disarms = 0

        if holds.acquire(.preWorkout) { arms += 1 }
        if holds.acquire(.activeWorkout) { arms += 1 }
        if holds.release(.preWorkout) { disarms += 1 }
        if holds.acquire(.liveWorkoutView) { arms += 1 }
        if holds.release(.liveWorkoutView) { disarms += 1 }
        XCTAssertTrue(holds.isActive, "activeWorkout must keep stream active after swiping LiveWorkoutView away")
        if holds.release(.activeWorkout) { disarms += 1 }

        XCTAssertEqual(arms, 1)
        XCTAssertEqual(disarms, 1)
        XCTAssertFalse(holds.isActive)
    }

    func testDuplicateAcquireAndExtraRelease() {
        var holds = RealtimeHolds()
        XCTAssertTrue(holds.acquire(.liveView))
        XCTAssertFalse(holds.acquire(.liveView))
        XCTAssertTrue(holds.release(.liveView))
        XCTAssertFalse(holds.release(.liveView))
        XCTAssertFalse(holds.release(.menuBar))
        XCTAssertFalse(holds.isActive)
    }
}
