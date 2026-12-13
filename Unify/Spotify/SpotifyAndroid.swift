#if os(macOS)
import AppKit
#endif
import Foundation

/// The client constants of the analysed Spotify Android package (9.2.0.26), as the Android app uses them.
/// They identify that client in its own protocol; they are not a developer app registration.
enum SpotifyAndroid {
    static let clientID = "9a8d2f0ce77a4e248bb71fefcb557637"
    static let version = "9.2.0.26"
    static let apiLevel = 36

    static var userAgent: String { "Spotify/\(version) Android/\(apiLevel) (\(deviceModel))" }

    /// The Mac's model identifier (`Mac15,6`, …).
    static let deviceModel: String = {
        var size = 0
        sysctlbyname("hw.model", nil, &size, nil, 0)
        guard size > 0 else { return "Mac" }
        var buffer = [CChar](repeating: 0, count: size)
        sysctlbyname("hw.model", &buffer, &size, nil, 0)
        let model = String(cString: buffer)
        return model.isEmpty ? "Mac" : model
    }()

    /// `NativeAndroidData` of the ClientToken request (protocol/02-client-token.md), filled with
    /// what this Mac can say about itself in those fields.
    static func deviceData() -> Data {
        #if os(macOS)
        let screen = NSScreen.main
        let scale = screen?.backingScaleFactor ?? 2
        let width = Int((screen?.frame.width ?? 1440) * scale)
        let height = Int((screen?.frame.height ?? 900) * scale)
        #else
        // The fields describe a screen of the size the Mac app falls back to.
        let scale = 2.0, width = 2880, height = 1800
        #endif
        let density = Int(160 * scale)
        let version = ProcessInfo.processInfo.operatingSystemVersion
        return proto { data in
            data.message(1) { dimensions in
                dimensions.int(1, width)
                dimensions.int(2, height)
                dimensions.int(3, Int(Double(min(width, height)) / scale))
                dimensions.int(4, density)
                dimensions.int(5, density)
            }
            data.string(2, "\(version.majorVersion).\(version.minorVersion)")
            data.int(3, apiLevel)
            data.string(4, "mac")
            data.string(5, deviceModel)
            data.string(6, "Apple")
            data.string(7, "Apple")
            data.int(8, 16)
        }
    }
}

struct SpotifyFailure: LocalizedError {
    enum Kind { case general, authRequired, protocolRefused, rateLimited }
    let message: String
    var status: Int?
    var kind: Kind = .general
    var errorDescription: String? { message }

    static func auth(_ message: String = "Sign in to your Spotify account again.") -> SpotifyFailure {
        SpotifyFailure(message: message, status: 401, kind: .authRequired)
    }
}

/// Spotify's Google sign-in: Google's authorization page for Spotify's own Google client, and the
/// redirect it sends back (protocol/03-login5.md; the Android app's SpotifyGoogleSignIn).
enum SpotifyGoogle {
    static let redirectURI = "https://accounts.spotify.com/login/google/redirect"
    /// The client both `accounts.spotify.com/login/google` and the 9.2 app use.
    private static let client = "1046568431490-ij1gi5shcp2gtorls09frkc56d4mjbe2.apps.googleusercontent.com"

    /// Google's authorization page, asking for a code and an ID token at once: Spotify signs in with either.
    static func authorizationURL(state: String, nonce: String) -> URL {
        URL(static: "https://accounts.google.com/o/oauth2/v2/auth").appendingQuery([
            ("response_type", "code id_token"), ("client_id", client), ("scope", "openid email profile"),
            ("redirect_uri", redirectURI), ("state", state), ("nonce", nonce), ("prompt", "select_account"),
        ])
    }

    struct Redirect {
        var code: String?
        var idToken: String?
        var error: String?
    }

    /// The code and ID token Google returns to Spotify's page, or the error. Nil for any other address.
    /// The hybrid response comes in the fragment, a code-only one in the query: both are read.
    static func redirect(_ url: URL) -> Redirect? {
        guard url.scheme == "https", url.host == "accounts.spotify.com",
              url.path.trimmingCharacters(in: CharacterSet(charactersIn: "/")) == "login/google/redirect" else { return nil }
        let fragment = url.fragment.flatMap { URL(string: "https://x/?\($0)") }
        func value(_ name: String) -> String? { (fragment?.queryValue(name) ?? url.queryValue(name))?.nilIfEmpty }
        let code = value("code")
        let idToken = value("id_token")
        if code != nil || idToken != nil { return Redirect(code: code, idToken: idToken) }
        return Redirect(error: value("error") ?? "no_code")
    }
}

/// `LoginRequest` field of `GoogleSignInCredential` (accepted as a credential in v4).
let GOOGLE_SIGN_IN = 108
