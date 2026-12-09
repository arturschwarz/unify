import XCTest

/// Under tests the keychain is a store in memory: the test runner is not a program the login
/// keychain's items trust, and reaching them from it would put up a password prompt.
final class KeychainTests: XCTestCase {
    func testTestsKeepSecretsInMemory() {
        let account = "tests.\(UUID().uuidString)"
        XCTAssertNil(Keychain.load(account: account))
        Keychain.saveJSON(["token": "abc"], account: account)
        XCTAssertEqual(Keychain.loadJSON(account: account)?.string("token"), "abc")
        Keychain.delete(account: account)
        XCTAssertNil(Keychain.load(account: account))
    }
}
