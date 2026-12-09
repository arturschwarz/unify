import Foundation
import JavaScriptCore

/// Unscrambles web stream addresses with yt-dlp's solver (`Solver/`, the scripts the Android app's InnerTubeX
/// ships, Unlicense with meriyah (ISC) and astring (MIT) inside): it parses YouTube's player script
/// and runs the two functions that turn a `signatureCipher` and the `n` parameter into usable ones.
/// The player script runs in a JavaScriptCore context, which has no network or DOM access.
actor YouTubeSolver {
    static let shared = YouTubeSolver()

    struct Solutions: Equatable {
        var n: [String: String] = [:]
        var signatures: [String: String] = [:]
    }

    private var context: JSContext?
    /// The latest player script in the solver's quicker, preprocessed form.
    private var preprocessed: (player: Int, script: String)?

    func solve(playerScript: String, n: [String], signatures: [String]) throws -> Solutions {
        let context = try loaded()
        var input: [String: Any] = ["requests": [["type": "n", "challenges": n], ["type": "sig", "challenges": signatures]]]
        if let preprocessed, preprocessed.player == playerScript.hashValue {
            input["type"] = "preprocessed"
            input["preprocessed_player"] = preprocessed.script
        } else {
            input["type"] = "player"
            input["player"] = playerScript
            input["output_preprocessed"] = true
        }
        context.exception = nil
        let encoded = String(decoding: try JSONSerialization.data(withJSONObject: input), as: UTF8.self)
        context.setObject(encoded, forKeyedSubscript: "unifyInput" as NSString)
        guard let output = context.evaluateScript("JSON.stringify(jsc(JSON.parse(unifyInput)))"), context.exception == nil,
              let text = output.toString(), let result = try? parseJSONObject(Data(text.utf8)) else {
            throw YouTubeFailure(message: "The player script could not be solved: \(context.exception?.toString() ?? "no answer")")
        }
        guard result.string("type") == "result" else {
            throw YouTubeFailure(message: "The player script could not be solved: \(result.string("error") ?? "unknown")")
        }
        if let script = result.string("preprocessed_player") { preprocessed = (playerScript.hashValue, script) }
        let responses = result.objects("responses")
        func data(_ index: Int, wanted: [String]) throws -> [String: String] {
            guard !wanted.isEmpty else { return [:] }
            guard index < responses.count, let data = responses[index]["data"] as? [String: String],
                  wanted.allSatisfy({ data[$0]?.isEmpty == false }) else {
                let reason = index < responses.count ? responses[index].string("error") : nil
                throw YouTubeFailure(message: "The stream address could not be unscrambled: \(reason ?? "no answer")")
            }
            return data
        }
        return Solutions(n: try data(0, wanted: n), signatures: try data(1, wanted: signatures))
    }

    private func loaded() throws -> JSContext {
        if let context { return context }
        guard let context = JSContext() else { throw YouTubeFailure(message: "JavaScript is unavailable.") }
        for name in ["yt.solver.lib.min", "yt.solver.core.min"] {
            guard let url = Bundle(for: Marker.self).url(forResource: name, withExtension: "js"),
                  let script = try? String(contentsOf: url, encoding: .utf8) else {
                throw YouTubeFailure(message: "The player script solver is missing from the app.")
            }
            context.evaluateScript(script)
            // The core expects the library's parser and printer as globals.
            if name == "yt.solver.lib.min" { context.evaluateScript("Object.assign(globalThis, lib);") }
            if let exception = context.exception { throw YouTubeFailure(message: "The solver did not load: \(exception)") }
        }
        // The player's start-up code registers a clean-up on an object that, outside a browser, never got
        // the method; without this stand-in it stops there and nothing is solved.
        context.evaluateScript("""
            Object.defineProperty(Object.prototype, 'addOnDisposeCallback',
                { value: function () {}, writable: true, enumerable: false, configurable: true });
            """)
        self.context = context
        return context
    }

    private final class Marker {}
}

/// A web format's address, scrambled or not, and what has to be solved before it can be used.
struct ScrambledAddress: Equatable {
    var base: String
    /// The scrambled signature, and the query parameter its solution goes in.
    var signature: String?
    var signatureParameter = "sig"
    var n: String?

    init?(_ format: YouTubeFormat) {
        if let url = format.url {
            base = url
        } else {
            guard let cipher = format.signatureCipher else { return nil }
            var parts = [String: String]()
            for part in cipher.split(separator: "&") {
                let pieces = part.split(separator: "=", maxSplits: 1).map(String.init)
                parts[pieces[0]] = pieces.count > 1 ? pieces[1].removingPercentEncoding : ""
            }
            guard let url = parts["url"], let signature = parts["s"], !signature.isEmpty else { return nil }
            base = url
            self.signature = signature
            signatureParameter = parts["sp"] ?? "sig"
        }
        n = base.firstMatch("[?&]n=([^&]+)")?[1]
    }

    /// The usable address, or nil when a solution is missing.
    func solved(_ solutions: YouTubeSolver.Solutions) -> String? {
        var address = base
        if let n {
            guard let solution = solutions.n[n], let range = address.range(of: "n=\(n)") else { return nil }
            address.replaceSubrange(range, with: "n=\(solution)")
        }
        if let signature {
            let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-_."))
            guard let solution = solutions.signatures[signature]?.addingPercentEncoding(withAllowedCharacters: allowed) else { return nil }
            address += (address.contains("?") ? "&" : "?") + "\(signatureParameter)=\(solution)"
        }
        return address
    }
}
