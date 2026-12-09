// Follows the Android app's YouTubeDecipher (from Resona, MIT; transforms from yt-dlp-android, MIT).
import Foundation
import JavaScriptCore

/// Only needed when every direct client fails and the web client returns a signature-ciphered format.
/// The transform functions live in YouTube's player script and run in a JavaScriptCore context,
/// which has no network or DOM access.
final class YouTubeDecipher: @unchecked Sendable {
    static let shared = YouTubeDecipher()

    private let lock = NSLock()
    private var signatureFunctions: [Int: String] = [:]
    private var nFunctions: [Int: String] = [:]
    private static let fullPlayer = "__FULL_PLAYER_JS__"
    private static let nParameter = "([?&]n=)([^&]+)"

    func playableURL(_ format: YouTubeFormat, playerScript: String?) throws -> String {
        if let direct = format.url { return direct }
        guard let cipher = format.signatureCipher else { throw YouTubeFailure(message: "Format \(format.itag) has no address.") }
        guard let js = playerScript else { throw YouTubeFailure(message: "Format \(format.itag) needs the player script.") }
        var parameters = [String: String]()
        for part in cipher.split(separator: "&") {
            let pieces = part.split(separator: "=", maxSplits: 1).map(String.init)
            parameters[pieces[0]] = pieces.count > 1 ? pieces[1] : ""
        }
        guard let encrypted = parameters["s"]?.removingPercentEncoding else { throw YouTubeFailure(message: "Missing signature.") }
        guard let base = parameters["url"]?.removingPercentEncoding else { throw YouTubeFailure(message: "Missing address.") }
        let name = parameters["sp"] ?? "sig"
        let function = try cached(&signatureFunctions, js) { try signatureFunction(js) }
        guard let signature = execute(function, encrypted) else { throw YouTubeFailure(message: "The signature could not be computed.") }
        return try transformN("\(base)&\(name)=\(signature)", js: js)
    }

    /// A web client's direct address with its `n` parameter transformed, without which it is throttled
    /// or refused.
    func unthrottled(_ address: String, playerScript: String?) throws -> String {
        guard let playerScript else { return address }
        return try transformN(address, js: playerScript)
    }

    private func cached(_ store: inout [Int: String], _ js: String, _ make: () throws -> String) throws -> String {
        lock.lock()
        defer { lock.unlock() }
        if let known = store[js.hashValue] { return known }
        let made = try make()
        store[js.hashValue] = made
        return made
    }

    private func transformN(_ url: String, js: String) throws -> String {
        guard let match = url.firstMatch(Self.nParameter) else { return url }
        let value = match[2]
        let function = try cached(&nFunctions, js) { nFunction(js) }
        let transformed = function == Self.fullPlayer ? evaluate("\(js)\n;\(discoveryScript(value))") : execute(function, value)
        return url.replacingOccurrences(of: match[0], with: match[1] + (transformed ?? value))
    }

    private func signatureFunction(_ js: String) throws -> String {
        let patterns = ["\\.sig\\|\\|([a-zA-Z0-9$]+)\\(", "\\.signature\\s*=\\s*([a-zA-Z0-9$]+)\\(", "\"signature\"\\s*,\\s*([a-zA-Z0-9$]+)\\("]
        guard let name = patterns.lazy.compactMap({ js.firstMatch($0)?[1] }).first else {
            throw YouTubeFailure(message: "Signature function not found.")
        }
        guard let main = JSSource.functionBody(js, name: name) else { throw YouTubeFailure(message: "Signature function unreadable.") }
        if let helperName = main.firstMatch("([a-zA-Z0-9$]{2,4})\\.[a-zA-Z0-9$]+\\(")?[1],
           let helper = JSSource.objectLiteral(js, name: helperName) {
            return "(function(){var \(helperName)=\(helper);\nreturn \(main);})()"
        }
        return main
    }

    private func nFunction(_ js: String) -> String {
        let patterns = [
            "\\.get\\(\"n\"\\)\\)&&\\([a-zA-Z0-9_$]+=([a-zA-Z0-9_\\[\\]$]{2,40})\\(",
            "[a-zA-Z0-9_$]+&&\\([a-zA-Z0-9_$]+=([a-zA-Z0-9_\\[\\]$]{2,40})\\([a-zA-Z0-9_$]",
            "\\.get\\(\"n\"\\)\\)&&\\([a-zA-Z_$]=([a-zA-Z0-9_$]{2,4})\\[",
            "([a-zA-Z0-9_$]{3,})\\s*=\\s*function\\s*\\([a-zA-Z_$]\\)\\s*\\{var\\s+[a-zA-Z_$]\\s*=\\s*[a-zA-Z_$]\\.split\\(\"\"\\)",
        ]
        var name = patterns.lazy.compactMap { js.firstMatch($0)?[1] }.first
        if let raw = name, raw.contains("[") {
            let array = String(raw.prefix { $0 != "[" })
            let index = Int(raw.drop { $0 != "[" }.dropFirst().prefix { $0 != "]" }) ?? 0
            let escaped = NSRegularExpression.escapedPattern(for: array)
            let items = js.firstMatch("var\\s+\(escaped)\\s*=\\s*\\[([^\\]]+)]")?[1].split(separator: ",")
            name = items.flatMap { index < $0.count ? $0[index].trimmed : nil }
        }
        if let name, let body = JSSource.functionBody(js, name: name), plausibleN(body) { return body }
        return Self.fullPlayer
    }

    private func plausibleN(_ function: String) -> Bool {
        let a = "abcdefghijklmnopq", b = "qponmlkjihgfedcba"
        guard let first = execute(function, a), let second = execute(function, b) else { return false }
        func transformed(_ result: String, _ input: String) -> Bool {
            result != input && result != "undefined" && result != "null" && (5...(input.count + 2)).contains(result.count) &&
                result.matches("[A-Za-z0-9_-]+") && !result.matches("[0-9a-f]+")
        }
        return transformed(first, a) && transformed(second, b) && first != second
    }

    private func execute(_ function: String, _ argument: String) -> String? {
        let quoted = String(data: try! JSONSerialization.data(withJSONObject: [argument]), encoding: .utf8)!.dropFirst().dropLast()
        return evaluate("(function(){var fn=\(function);return fn(\(quoted));})();")
    }

    private func evaluate(_ script: String) -> String? {
        guard let context = JSContext() else { return nil }
        context.exceptionHandler = { _, _ in }
        guard let value = context.evaluateScript(script), !value.isUndefined, !value.isNull else { return nil }
        return value.toString()
    }

    private func discoveryScript(_ value: String) -> String {
        let escaped = value.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
        return """
        (function(){
          var nVal="\(escaped)",ti="abcdefghijklmnopq",ti2="qponmlkjihgfedcbaZ",res=nVal;
          function ok(r,i){return typeof r==='string'&&r!==i&&r!=='undefined'&&r!=='null'&&r.indexOf('=')<0&&r.indexOf('+')<0&&r.indexOf('/')<0&&r.indexOf(':')<0&&r.length>=5&&r.length<=i.length+2&&/^[A-Za-z0-9_-]+$/.test(r)&&!/^[0-9a-f]+$/.test(r);}
          function real(fn){try{var a=fn(ti),b=fn(ti2);return ok(a,ti)&&ok(b,ti2)&&a!==b;}catch(e){return false;}}
          try{var g=globalThis._yt_player||{};var keys=Object.keys(g).filter(function(k){return k.length>=2&&k.length<=4&&typeof g[k]==='function';});
            for(var i=0;i<keys.length;i++){if(real(g[keys[i]])){res=g[keys[i]](nVal);break;}}}catch(e){}
          return res;
        })()
        """
    }
}

/// Pulls a function or an object literal out of the player script by matching braces.
enum JSSource {
    static func functionBody(_ js: String, name: String) -> String? {
        let escaped = NSRegularExpression.escapedPattern(for: name)
        guard let regex = try? NSRegularExpression(pattern: "(?:\(escaped)\\s*=\\s*function|function\\s+\(escaped))\\s*\\([^)]*\\)\\s*\\{"),
              let match = regex.firstMatch(in: js, range: NSRange(js.startIndex..., in: js)),
              let range = Range(match.range, in: js) else { return nil }
        guard let open = js[range].firstIndex(of: "{"), let close = matchingBrace(js, open: open) else { return nil }
        return String(js[range.lowerBound...close])
    }

    static func objectLiteral(_ js: String, name: String) -> String? {
        let escaped = NSRegularExpression.escapedPattern(for: name)
        guard let regex = try? NSRegularExpression(pattern: "var\\s+\(escaped)\\s*=\\s*\\{"),
              let match = regex.firstMatch(in: js, range: NSRange(js.startIndex..., in: js)),
              let range = Range(match.range, in: js),
              let open = js[range].firstIndex(of: "{"), let close = matchingBrace(js, open: open) else { return nil }
        return String(js[open...close])
    }

    static func matchingBrace(_ js: String, open: String.Index) -> String.Index? {
        var depth = 0
        var quote: Character?
        var previous: Character = " "
        var index = open
        while index < js.endIndex {
            let character = js[index]
            if let current = quote {
                if character == current && previous != "\\" { quote = nil }
            } else {
                switch character {
                case "\"", "'", "`": quote = character
                case "{": depth += 1
                case "}":
                    depth -= 1
                    if depth == 0 { return index }
                default: break
                }
            }
            previous = character
            index = js.index(after: index)
        }
        return nil
    }
}
