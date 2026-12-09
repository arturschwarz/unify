// Runs the PoToken web page with a stand-in for BotGuard and hand-built attestation answers, without
// talking to YouTube. The unit test runner cannot host a web view, so this is its own program:
//
//   swiftc -swift-version 5 -o /tmp/potoken-check Unify/Core/{HTTP,JSON}.swift Unify/YouTube/PoToken*.swift \
//     scripts/potoken-check/main.swift && /tmp/potoken-check
import AppKit

var failures = 0
func expect<T: Equatable>(_ got: T, _ wanted: T, _ what: String) {
    print(got == wanted ? "ok    \(what)" : "FAIL  \(what): got \(got), wanted \(wanted)")
    if got != wanted { failures += 1 }
}

/// A BotGuard that mints "first byte of the integrity token, then the identifier".
let interpreter = """
window.STANDIN = { a: function (program, ready) {
    ready(function (done, args) {
        args[2].push(function (integrity) {
            return function (id) { return new Uint8Array([integrity[0]].concat(Array.from(id))); };
        });
        done('response to ' + program);
    }, null, null, null);
} };
"""
var calls = [[String]]()
let standIn: PoTokenPage.Service = { endpoint, body in
    calls.append([endpoint] + body.dropFirst())
    if endpoint == "Create" {
        let fields: [Any] = ["id", [NSNull(), interpreter], NSNull(), "hash", "prog", "STANDIN", NSNull(), "state"]
        let hidden = Data(try JSONSerialization.data(withJSONObject: fields).map { $0 &- 97 }).base64EncodedString()
        return try JSONSerialization.data(withJSONObject: [NSNull(), hidden])
    }
    return try JSONSerialization.data(withJSONObject: [Data([7]).base64EncodedString(), 3600])
}

_ = NSApplication.shared
Task { @MainActor in
    do {
        let page = try await PoTokenPage.load(service: standIn)
        expect(calls, [["Create"], ["GenerateIT", "response to prog"]], "runs the challenge and returns BotGuard's answer")
        expect(page.expired, false, "the integrity token is current")
        expect(PoTokenMessages.bytes(base64: try await page.mint("ab")) ?? [], [7, 97, 98], "mints from the integrity token")

        var loads = 0
        let tokens = PoTokens {
            loads += 1
            return try await PoTokenPage.load(service: standIn)
        }
        async let first = tokens.pair(videoID: "v1", visitor: "me")
        async let second = tokens.pair(videoID: "v2", visitor: "me")
        let (a, b) = try await (first, second)
        expect(loads, 1, "asked at once, one page is loaded")
        expect(a.session, b.session, "one session token per visitor")
        expect(PoTokenMessages.bytes(base64: a.session) ?? [], [7] + Array("me".utf8), "the session token is bound to the visitor")
        expect(PoTokenMessages.bytes(base64: b.video) ?? [], [7] + Array("v2".utf8), "the video token is bound to the video")
        _ = try await tokens.pair(videoID: "v1", visitor: "other")
        expect(loads, 2, "a new visitor gets its own page")
    } catch {
        print("FAIL  \(error)")
        failures += 1
    }
    exit(failures == 0 ? 0 : 1)
}
NSApplication.shared.run()
