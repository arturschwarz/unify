import XCTest

/// What follows a track in the queue under each repeat mode. Pure values: no playback.
final class QueueTests: XCTestCase {
    func testWithoutRepeatTheQueueEnds() {
        XCTAssertEqual(RepeatMode.off.following(0, count: 3, automatic: true), 1)
        XCTAssertNil(RepeatMode.off.following(2, count: 3, automatic: true))
        XCTAssertNil(RepeatMode.off.following(2, count: 3, automatic: false), "Next does nothing at the end")
    }

    func testRepeatAllGoesBackToTheFirstTrack() {
        XCTAssertEqual(RepeatMode.all.following(1, count: 3, automatic: true), 2)
        XCTAssertEqual(RepeatMode.all.following(2, count: 3, automatic: true), 0)
        XCTAssertEqual(RepeatMode.all.following(2, count: 3, automatic: false), 0)
        XCTAssertEqual(RepeatMode.all.following(0, count: 1, automatic: true), 0, "a single track plays again")
    }

    func testRepeatOneHoldsATrackOnlyAsItEnds() {
        XCTAssertEqual(RepeatMode.one.following(1, count: 3, automatic: true), 1)
        XCTAssertEqual(RepeatMode.one.following(1, count: 3, automatic: false), 2, "Next still moves on")
        XCTAssertNil(RepeatMode.one.following(2, count: 3, automatic: false))
    }

    func testTheButtonCyclesThroughTheModes() {
        XCTAssertEqual(RepeatMode.off.cycled, .all)
        XCTAssertEqual(RepeatMode.all.cycled, .one)
        XCTAssertEqual(RepeatMode.one.cycled, .off)
        XCTAssertNil(RepeatMode.off.following(0, count: 0, automatic: true))
    }
}
