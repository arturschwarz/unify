import XCTest

/// Walks through the iPhone app's screens against the live services, without an account, and keeps a
/// screenshot of each where `SCREENSHOTS` points (`TEST_RUNNER_SCREENSHOTS=… xcodebuild test`).
/// Opt-in like the other live tests: `TEST_RUNNER_UNIFY_LIVE=1`.
final class WalkthroughTests: XCTestCase {
    private var folder: URL?

    override func setUpWithError() throws {
        let environment = ProcessInfo.processInfo.environment
        try XCTSkipUnless(environment["UNIFY_LIVE"] == "1", "Live tests are opt-in: set UNIFY_LIVE=1.")
        folder = environment["SCREENSHOTS"].map { URL(fileURLWithPath: $0, isDirectory: true) }
        continueAfterFailure = false
    }

    private func shot(_ name: String) {
        let screenshot = XCUIScreen.main.screenshot()
        let attachment = XCTAttachment(screenshot: screenshot)
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
        if let folder { try? screenshot.pngRepresentation.write(to: folder.appendingPathComponent(name + ".png")) }
    }

    @MainActor
    func testWalkThroughTheScreens() throws {
        let app = XCUIApplication()
        app.launchArguments += ["-onboarding.done", "YES"]
        app.launch()

        // "New Music", or "New Music for You" once something was played.
        let releases = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH 'New Music'")).firstMatch
        XCTAssertTrue(releases.waitForExistence(timeout: 20), "Home shows new releases")
        shot("1-home")

        app.buttons["Library"].firstMatch.tap()
        XCTAssertTrue(app.navigationBars["Library"].waitForExistence(timeout: 5))
        shot("2-library")

        app.buttons["Search"].firstMatch.tap()
        let field = app.searchFields.firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        field.tap()
        field.typeText("Daft Punk Get Lucky\n")
        let firstResult = app.cells.firstMatch
        XCTAssertTrue(firstResult.waitForExistence(timeout: 20), "the search finds songs")
        shot("3-search")

        firstResult.tap()
        // Each tab has its mini player: the one shown is the one to tap.
        let minis = app.descendants(matching: .any).matching(identifier: "miniPlayer")
        XCTAssertTrue(minis.firstMatch.waitForExistence(timeout: 10), "the mini player shows the song")
        XCTAssertTrue(app.buttons["Pause"].firstMatch.waitForExistence(timeout: 30), "the song starts playing")
        shot("4-playing")

        let mini = try XCTUnwrap(minis.allElementsBoundByIndex.first { $0.isHittable })
        mini.tap()
        XCTAssertTrue(app.buttons["Close Now Playing"].waitForExistence(timeout: 5))
        sleep(2)
        shot("5-now-playing")
        app.buttons["Up Next"].tap()
        sleep(1)
        shot("6-up-next")
        app.buttons["Close Now Playing"].tap()

        app.buttons["Home"].firstMatch.tap()
        app.buttons["Settings"].firstMatch.tap()
        XCTAssertTrue(app.navigationBars["Settings"].waitForExistence(timeout: 5))
        shot("7-settings")
        app.staticTexts["Accounts"].firstMatch.tap()
        XCTAssertTrue(app.navigationBars["Accounts"].waitForExistence(timeout: 5))
        shot("8-accounts")
    }
}
