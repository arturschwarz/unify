// The client list follows the Android app, which ported it from Resona (MIT, Copyright (c) 2026 Code.Saksham),
// whose list comes from yt-dlp-android (MIT, Copyright (c) 2026 Hamzeh Lahwani).
import Foundation

/// InnerTube identities tried in order to resolve a playable audio stream without a Google account.
/// Which ones work anonymously changes over time.
struct YouTubeClient: Hashable {
    let name: String
    let number: String
    let version: String
    let userAgent: String
    var androidSDKVersion: Int?
    var extraFields: [String: String] = [:]
    var apiKey: String?
    var usesPlaybackContext = false
    /// The signature timestamp comes from the web player script and only suits browser clients.
    var sendsSignatureTimestamp = false
    var embedded = false
    /// A web client asked with a proof-of-origin token, when YouTube puts its bot check on the others.
    var attested = false
    /// For the account's clients: whether the stream address needs a proof-of-origin token.
    var needsStreamToken = false
    var host = "www.youtube.com"

    static func == (lhs: Self, rhs: Self) -> Bool { lhs.name == rhs.name }
    func hash(into hasher: inout Hasher) { hasher.combine(name) }

    private static let webAPIKey = "AIzaSyAO_FJ2SlqU8Q4STEHLGCilw_Y9_11qcW8"

    static let all: [YouTubeClient] = [
        YouTubeClient(
            name: "VISIONOS", number: "101", version: "0.1",
            userAgent: "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Safari/605.1.15",
            extraFields: ["osName": "visionOS", "osVersion": "1.3.21O771", "deviceMake": "Apple", "deviceModel": "RealityDevice14,1"],
            usesPlaybackContext: true
        ),
        YouTubeClient(
            name: "ANDROID_VR", number: "28", version: "1.65.10",
            userAgent: "com.google.android.apps.youtube.vr.oculus/1.65.10 (Linux; U; Android 12L; eureka-user Build/SQ3A.220605.009.A1) gzip",
            androidSDKVersion: 32,
            extraFields: ["osName": "Android", "osVersion": "12L", "deviceMake": "Oculus", "deviceModel": "Quest 3"],
            usesPlaybackContext: true
        ),
        YouTubeClient(
            name: "ANDROID", number: "3", version: "21.02.35",
            userAgent: "com.google.android.youtube/21.02.35 (Linux; U; Android 11) gzip",
            androidSDKVersion: 30, extraFields: ["osName": "Android", "osVersion": "11"], usesPlaybackContext: true
        ),
        YouTubeClient(
            name: "TVHTML5_SIMPLY_EMBEDDED_PLAYER", number: "85", version: "2.0",
            userAgent: "Mozilla/5.0 (SMART-TV; LINUX; Tizen 6.0) AppleWebKit/538.1 (KHTML, like Gecko) Version/6.0 TV Safari/538.1",
            usesPlaybackContext: true, embedded: true
        ),
        YouTubeClient(
            name: "IOS", number: "5", version: "21.02.3",
            userAgent: "com.google.ios.youtube/21.02.3 (iPhone16,2; U; CPU iOS 18_3_2 like Mac OS X;)",
            extraFields: ["osName": "iPhone", "osVersion": "18.3.2.22D82", "deviceMake": "Apple", "deviceModel": "iPhone16,2"],
            usesPlaybackContext: true
        ),
        YouTubeClient(
            name: "MWEB", number: "2", version: "2.20260115.01.00",
            userAgent: "Mozilla/5.0 (iPad; CPU OS 16_7_10 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/16.6 Mobile/15E148 Safari/604.1,gzip(gfe)",
            apiKey: webAPIKey
        ),
        web,
    ]

    /// The web clients a BotGuard token vouches for, mobile web first.
    static let attesting: [YouTubeClient] = [
        YouTubeClient(
            name: "MWEB", number: "2", version: "2.20260115.01.00",
            userAgent: "Mozilla/5.0 (iPad; CPU OS 16_7_10 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/16.6 Mobile/15E148 Safari/604.1,gzip(gfe)",
            apiKey: webAPIKey, usesPlaybackContext: true, sendsSignatureTimestamp: true, attested: true
        ),
        YouTubeClient(
            name: "WEB", number: "1", version: web.version, userAgent: web.userAgent, extraFields: web.extraFields,
            apiKey: webAPIKey, usesPlaybackContext: true, sendsSignatureTimestamp: true, attested: true
        ),
    ]

    private static let accountAgent = "Mozilla/5.0 (Windows NT 10.0; Win64; x64; rv:140.0) Gecko/20100101 Firefox/140.0"

    /// The web clients asked with the signed-in account, as the Android app's InnerTubeX does, in its order.
    static let account: [YouTubeClient] = [
        YouTubeClient(name: "WEB_REMIX", number: "67", version: "1.20260707.12.00", userAgent: accountAgent,
                      usesPlaybackContext: true, sendsSignatureTimestamp: true, needsStreamToken: true, host: "music.youtube.com"),
        YouTubeClient(name: "WEB_EMBEDDED_PLAYER", number: "56", version: "2.20260708.00.00", userAgent: accountAgent,
                      usesPlaybackContext: true, sendsSignatureTimestamp: true, embedded: true),
        YouTubeClient(name: "WEB_CREATOR", number: "62", version: "1.20260708.06.00", userAgent: accountAgent,
                      usesPlaybackContext: true, sendsSignatureTimestamp: true, needsStreamToken: true),
    ]

    static let web = YouTubeClient(
        name: "WEB", number: "1", version: "2.20260114.08.00",
        userAgent: "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/120.0.0.0 Safari/537.36",
        extraFields: ["originalUrl": "https://www.youtube.com", "platform": "DESKTOP"],
        apiKey: webAPIKey, usesPlaybackContext: true, sendsSignatureTimestamp: true
    )

    var playerURL: URL {
        URL(string: "https://www.youtube.com/youtubei/v1/player?prettyPrint=false" + (apiKey.map { "&key=\($0)" } ?? ""))!
    }

    func playerBody(videoID: String, signatureTimestamp: Int?, visitorData: String?, poToken: String? = nil) -> Data {
        var client: JSONObject = ["clientName": name, "clientVersion": version, "userAgent": userAgent, "hl": "en", "gl": "US"]
        if let androidSDKVersion { client["androidSdkVersion"] = androidSDKVersion }
        if let visitorData { client["visitorData"] = visitorData }
        if name == "WEB" { client["utcOffsetMinutes"] = 0 }
        for (key, value) in extraFields { client[key] = value }
        var body: JSONObject = ["context": ["client": client], "videoId": videoID, "racyCheckOk": true, "contentCheckOk": true]
        if let poToken { body["serviceIntegrityDimensions"] = ["poToken": poToken] }
        if embedded { body["thirdParty"] = ["embedUrl": "https://www.youtube.com/watch?v=\(videoID)"] }
        if usesPlaybackContext {
            var playback: JSONObject = ["html5Preference": "HTML5_PREF_WANTS"]
            if sendsSignatureTimestamp, let signatureTimestamp { playback["signatureTimestamp"] = signatureTimestamp }
            body["playbackContext"] = ["contentPlaybackContext": playback]
        }
        return jsonData(body)
    }
}
