import XCTest

/// Turning the introduction's pages with two-finger swipes.
@MainActor
final class OnboardingTests: XCTestCase {
    func testASwipeTurnsOnePageTheWayTheFingersGo() {
        let swipes = PageSwipes()
        swipes.begin()
        XCTAssertNil(swipes.step(fingersRight: -30, down: 2), "not far enough yet")
        XCTAssertEqual(swipes.step(fingersRight: -30, down: 2), 1, "fingers left: the next page")
        XCTAssertNil(swipes.step(fingersRight: -200, down: 0), "one page per swipe")

        swipes.begin()
        XCTAssertEqual(swipes.step(fingersRight: 60, down: 0), -1, "fingers right: the page before")
    }

    func testScrollingAPageDownIsNotASwipe() {
        let swipes = PageSwipes()
        swipes.begin()
        for _ in 0..<10 { XCTAssertNil(swipes.step(fingersRight: 20, down: 40)) }
    }
}
