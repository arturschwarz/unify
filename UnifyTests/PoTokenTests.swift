import XCTest

/// The token generator's messages, checked with hand-built answers (doubles). The web page that mints is
/// checked by `scripts/potoken-check`: the test runner cannot host a web view. Nothing talks to YouTube.
final class PoTokenTests: XCTestCase {
    private func challengeAnswer(interpreter: String, program: String, globalName: String, scrambled: Bool) throws -> Data {
        let fields: [Any] = ["id", [NSNull(), interpreter], NSNull(), "hash", program, globalName, NSNull(), "state"]
        guard scrambled else { return try JSONSerialization.data(withJSONObject: [fields]) }
        let plain = try JSONSerialization.data(withJSONObject: fields)
        let hidden = Data(plain.map { $0 &- 97 }).base64EncodedString()
        return try JSONSerialization.data(withJSONObject: [NSNull(), hidden])
    }

    func testChallengesAreReadPlainOrScrambled() throws {
        let expected = PoTokenMessages.Challenge(interpreter: "var a = 1", program: "prog", globalName: "VM")
        for scrambled in [false, true] {
            let data = try challengeAnswer(interpreter: "var a = 1", program: "prog", globalName: "VM", scrambled: scrambled)
            XCTAssertEqual(try PoTokenMessages.challenge(data), expected)
        }
        XCTAssertThrowsError(try PoTokenMessages.challenge(Data("{}".utf8)))
        XCTAssertThrowsError(try PoTokenMessages.challenge(Data("[[1]]".utf8)))
    }

    func testIntegrityTokenAndMintedTokenEncodings() throws {
        // YouTube's base64 uses the URL alphabet and dots for padding.
        XCTAssertEqual(PoTokenMessages.bytes(base64: "-_8."), [0xfb, 0xff])
        XCTAssertEqual(PoTokenMessages.token([0xfb, 0xff]), "-_8=")
        let answer = try PoTokenMessages.integrity(Data(#"["AQID",43200]"#.utf8))
        XCTAssertEqual(answer.token, [1, 2, 3])
        XCTAssertEqual(answer.lifetime, 43_200)
        XCTAssertThrowsError(try PoTokenMessages.integrity(Data(#"["AQID"]"#.utf8)))
    }

    func testTheStreamTokenGoesOnTheAddress() {
        XCTAssertEqual(YouTubeMusic.adding(streamToken: "ab-_=", to: "https://h/v?x=1%2C2"), "https://h/v?x=1%2C2&pot=ab-_%3D")
        XCTAssertEqual(YouTubeMusic.adding(streamToken: "t", to: "https://h/v"), "https://h/v?pot=t")
    }

    /// The signed-in token page gets the account's cookies for youtube.com, past the EU consent form.
    func testTheSignedInPageGetsTheAccountCookiesAndTheConsent() {
        let cookies = PoTokenPage.pageCookies("SAPISID=abc; __Secure-3PSID=x=y; PREF=hl=de")
        XCTAssertEqual(cookies.map(\.name), ["SAPISID", "__Secure-3PSID", "PREF", "SOCS"])
        XCTAssertEqual(cookies.first { $0.name == "__Secure-3PSID" }?.value, "x=y", "a value may hold an equals sign")
        XCTAssertTrue(cookies.allSatisfy { $0.domain == ".youtube.com" && $0.isSecure && $0.path == "/" })
        XCTAssertEqual(PoTokenPage.pageCookies("SOCS=CAESEw; SID=1").map(\.name), ["SOCS", "SID"], "a consent already given is kept")
    }
}
