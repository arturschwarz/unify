import XCTest

/// The pieces of playback with the account, checked with hand-built values (doubles). Nothing here
/// talks to YouTube or uses an account.
final class AccountPlaybackTests: XCTestCase {
    private func format(url: String? = nil, cipher: String? = nil) -> YouTubeFormat {
        YouTubeFormat(itag: 140, url: url, signatureCipher: cipher, mimeType: "audio/mp4", bitrate: 1, contentLength: 1)
    }

    func testScrambledAddressesAreSolvedAndPutTogether() throws {
        let cipher = "s=AB%3DCD&sp=sig&url=https%3A%2F%2Fr1.googlevideo.com%2Fvideoplayback%3Fexpire%3D1%26n%3Dxyz%26a%3Db"
        let address = try XCTUnwrap(ScrambledAddress(format(cipher: cipher)))
        XCTAssertEqual(address.signature, "AB=CD")
        XCTAssertEqual(address.n, "xyz")
        let solved = address.solved(YouTubeSolver.Solutions(n: ["xyz": "NEW"], signatures: ["AB=CD": "SI=G"]))
        XCTAssertEqual(solved, "https://r1.googlevideo.com/videoplayback?expire=1&n=NEW&a=b&sig=SI%3DG")
        XCTAssertNil(address.solved(YouTubeSolver.Solutions(n: ["xyz": "NEW"])), "without the signature it is not usable")
    }

    func testAPlainAddressOnlyNeedsItsThrottlingParameter() throws {
        let plain = try XCTUnwrap(ScrambledAddress(format(url: "https://r1.googlevideo.com/v?n=abc")))
        XCTAssertNil(plain.signature)
        XCTAssertEqual(plain.solved(YouTubeSolver.Solutions(n: ["abc": "def"])), "https://r1.googlevideo.com/v?n=def")
        let without = try XCTUnwrap(ScrambledAddress(format(url: "https://r1.googlevideo.com/v?a=1")))
        XCTAssertEqual(without.solved(YouTubeSolver.Solutions()), "https://r1.googlevideo.com/v?a=1")
        XCTAssertNil(ScrambledAddress(format()))
        XCTAssertNil(ScrambledAddress(format(cipher: "sp=sig&url=https%3A%2F%2Fh")), "no signature to solve")
    }

    /// The solver's scripts load in JavaScriptCore and answer: given a script that is no YouTube
    /// player, it says why instead of crashing. Solving a real player needs the player itself.
    func testTheSolverLoadsAndRefusesWhatIsNotAPlayer() async {
        do {
            _ = try await YouTubeSolver.shared.solve(playerScript: "var a = 1;", n: ["abc"], signatures: [])
            XCTFail("there is nothing to solve with")
        } catch {
            XCTAssertTrue(error.localizedDescription.contains("could not be"), error.localizedDescription)
            XCTAssertFalse(error.localizedDescription.contains("did not load"), "the solver itself loads")
            XCTAssertFalse(error.localizedDescription.contains("missing from the app"))
        }
    }

    func testAWebStreamIsReadAsFromItsPageWithTheAccountsCookie() {
        let remix = YouTubeMusic.mediaHeaders(client: "WEB_REMIX", cookie: "A=1")
        XCTAssertEqual(remix["Origin"], "https://music.youtube.com")
        XCTAssertEqual(remix["Referer"], "https://music.youtube.com/")
        XCTAssertEqual(remix["Cookie"], "A=1")
        XCTAssertEqual(remix["Accept"], "*/*")
        XCTAssertEqual(YouTubeMusic.mediaHeaders(client: "WEB_CREATOR", cookie: "")["Origin"], "https://studio.youtube.com")
        XCTAssertEqual(YouTubeMusic.mediaHeaders(client: "WEB_EMBEDDED_PLAYER", cookie: "")["Origin"], "https://www.youtube.com")
    }

    func testAStreamIsFollowedToAnotherMediaServerOnly() {
        func request(_ address: String) -> URLRequest { URLRequest(url: URL(string: address)!) }
        var original = request("https://rr1---sn-a.googlevideo.com/videoplayback?x=1")
        original.setValue("bytes=0-99", forHTTPHeaderField: "Range")
        original.setValue("SAPISID=1", forHTTPHeaderField: "Cookie")

        let moved = NoRedirects.redirected(original, to: request("https://rr2---sn-b.googlevideo.com/videoplayback?y=2"))
        XCTAssertEqual(moved?.url?.host, "rr2---sn-b.googlevideo.com")
        XCTAssertEqual(moved?.value(forHTTPHeaderField: "Range"), "bytes=0-99")
        XCTAssertEqual(moved?.value(forHTTPHeaderField: "Cookie"), "SAPISID=1")

        XCTAssertNil(NoRedirects.redirected(original, to: request("https://example.com/")), "the cookie stays with YouTube")
        XCTAssertNil(NoRedirects.redirected(original, to: request("https://evilgooglevideo.com/")))
        XCTAssertNil(NoRedirects.redirected(original, to: request("http://rr2---sn-b.googlevideo.com/")), "never without TLS")
        let account = request("https://music.youtube.com/youtubei/v1/player")
        XCTAssertNil(NoRedirects.redirected(account, to: request("https://rr1---sn-a.googlevideo.com/")))
        XCTAssertNotNil(NoRedirects.redirected(account, to: request("https://music.youtube.com/other")))
    }

    func testTheSolverGetsTheAndroidAppsVariantOfThePlayer() {
        XCTAssertEqual(YouTubeMusic.solverVariant(of: "/s/player/4478f82b/player_es6_tcl.vflset/de_DE/base.js"),
                       "/s/player/4478f82b/player_ias.vflset/en_GB/base.js")
        XCTAssertNil(YouTubeMusic.solverVariant(of: "https://elsewhere/base.js"))
    }

    func testThePlayerCookieAsksForTheAppsLanguage() {
        XCTAssertEqual(playbackCookie("SAPISID=1; PREF=tz=Europe&hl=fr", language: "de", region: "DE"),
                       "SAPISID=1; PREF=tz=Europe&hl=de&gl=DE")
        XCTAssertEqual(playbackCookie("SAPISID=1", language: "en", region: "US"), "SAPISID=1; PREF=hl=en&gl=US")
    }

    func testTheAccountClientsAreTheAndroidAppsInItsOrder() {
        XCTAssertEqual(YouTubeClient.account.map(\.name), ["WEB_REMIX", "WEB_EMBEDDED_PLAYER", "WEB_CREATOR"])
        XCTAssertEqual(YouTubeClient.account.map(\.needsStreamToken), [true, false, true])
        XCTAssertEqual(YouTubeClient.account.first?.host, "music.youtube.com")
    }
}
