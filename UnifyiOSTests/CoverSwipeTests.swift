import XCTest

final class CoverSwipeTests: XCTestCase {
    func testASwipeCountsWhenFarOrQuick() {
        func step(_ distance: CGFloat, _ velocity: CGFloat = 0) -> Int { CoverSwipe.step(distance: distance, velocity: velocity, width: 400) }
        XCTAssertEqual(step(-150), 1, "to the left: the next song")
        XCTAssertEqual(step(150), -1, "to the right: the one before")
        XCTAssertEqual(step(-80), 0, "not far enough")
        XCTAssertEqual(step(-40, -900), 1, "short but quick")
        XCTAssertEqual(step(-150, 900), 0, "thrown back")
    }
}
