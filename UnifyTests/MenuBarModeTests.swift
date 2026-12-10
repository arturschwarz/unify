import XCTest

/// Only the Dock's Quit keeps Unify in the menu bar; every other way of quitting quits.
final class MenuBarModeTests: XCTestCase {
    func testQuitWithoutAnAppleEventIsTheMenu() {
        XCTAssertEqual(QuitRequest.classify(isQuitEvent: false, hasReason: false, senderBundleID: nil), .menu)
    }

    func testQuitFromTheDock() {
        XCTAssertEqual(QuitRequest.classify(isQuitEvent: true, hasReason: false, senderBundleID: "com.apple.dock"), .dock)
    }

    func testLoggingOutQuitsEvenThroughTheDock() {
        XCTAssertEqual(QuitRequest.classify(isQuitEvent: true, hasReason: true, senderBundleID: "com.apple.dock"), .system)
        XCTAssertEqual(QuitRequest.classify(isQuitEvent: true, hasReason: true, senderBundleID: "com.apple.loginwindow"), .system)
    }

    func testQuitFromAnotherApp() {
        XCTAssertEqual(QuitRequest.classify(isQuitEvent: true, hasReason: false, senderBundleID: "com.apple.Terminal"), .otherApp)
        XCTAssertEqual(QuitRequest.classify(isQuitEvent: true, hasReason: false, senderBundleID: nil), .otherApp)
    }
}
