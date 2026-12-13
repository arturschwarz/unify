import XCTest

/// The introduction on a fresh install offers every way to sign in to Spotify in the Sign In menu:
/// through Google, or with an email code or a password. Run on a fresh install (it skips once the
/// introduction was done).
final class IntroductionTests: XCTestCase {
    @MainActor
    func testSpotifyEmailCodeSignInIsOffered() throws {
        let app = XCUIApplication()
        app.launch()
        let next = app.buttons["Continue"]
        try XCTSkipUnless(next.waitForExistence(timeout: 10), "The introduction shows only on a fresh install.")
        next.tap()
        next.tap()
        let spotify = app.buttons["Sign in to Spotify"]
        XCTAssertTrue(spotify.waitForExistence(timeout: 5))
        spotify.tap()
        XCTAssertTrue(app.buttons["Continue with Google"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["Password"].exists)
        let choices = XCUIScreen.main.screenshot()
        if let folder = ProcessInfo.processInfo.environment["SCREENSHOTS"] {
            try? choices.pngRepresentation.write(to: URL(fileURLWithPath: folder).appendingPathComponent("intro-spotify-choices.png"))
        }
        app.buttons["Email Code"].tap()
        XCTAssertTrue(app.textFields["Email address"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["Send Code"].exists)
        let attachment = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        attachment.lifetime = .keepAlways
        add(attachment)
        if let folder = ProcessInfo.processInfo.environment["SCREENSHOTS"] {
            try? XCUIScreen.main.screenshot().pngRepresentation.write(to: URL(fileURLWithPath: folder).appendingPathComponent("intro-spotify.png"))
        }
    }
}
