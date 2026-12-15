// The client list follows Melo, which ported it from Resona (MIT, Copyright (c) 2026 Code.Saksham),
// whose list comes from yt-dlp-android (MIT, Copyright (c) 2026 Hamzeh Lahwani).
package de.arturschwarz.unify.youtube

import de.arturschwarz.unify.core.bytes
import org.json.JSONObject

/**
 * InnerTube identities tried in order to resolve a playable audio stream without a Google account.
 * Which ones work anonymously changes over time.
 */
data class YouTubeClient(
    val name: String,
    val number: String,
    val version: String,
    val userAgent: String,
    val androidSDKVersion: Int? = null,
    val extraFields: Map<String, String> = emptyMap(),
    val apiKey: String? = null,
    val usesPlaybackContext: Boolean = false,
    /** The signature timestamp comes from the web player script and only suits browser clients. */
    val sendsSignatureTimestamp: Boolean = false,
    val embedded: Boolean = false,
    /** A web client asked with a proof-of-origin token, when YouTube puts its bot check on the others. */
    val attested: Boolean = false,
    /** For the account's clients: whether the stream address needs a proof-of-origin token. */
    val needsStreamToken: Boolean = false,
    val host: String = "www.youtube.com",
) {
    val playerURL: String
        get() = "https://www.youtube.com/youtubei/v1/player?prettyPrint=false" + (apiKey?.let { "&key=$it" } ?: "")

    fun playerBody(videoID: String, signatureTimestamp: Int?, visitorData: String?, poToken: String? = null): ByteArray {
        val client = JSONObject().put("clientName", name).put("clientVersion", version).put("userAgent", userAgent).put("hl", "en").put("gl", "US")
        androidSDKVersion?.let { client.put("androidSdkVersion", it) }
        visitorData?.let { client.put("visitorData", it) }
        if (name == "WEB") client.put("utcOffsetMinutes", 0)
        for ((key, value) in extraFields) client.put(key, value)
        val body = JSONObject().put("context", JSONObject().put("client", client)).put("videoId", videoID)
            .put("racyCheckOk", true).put("contentCheckOk", true)
        poToken?.let { body.put("serviceIntegrityDimensions", JSONObject().put("poToken", it)) }
        if (embedded) body.put("thirdParty", JSONObject().put("embedUrl", "https://www.youtube.com/watch?v=$videoID"))
        if (usesPlaybackContext) {
            val playback = JSONObject().put("html5Preference", "HTML5_PREF_WANTS")
            if (sendsSignatureTimestamp && signatureTimestamp != null) playback.put("signatureTimestamp", signatureTimestamp)
            body.put("playbackContext", JSONObject().put("contentPlaybackContext", playback))
        }
        return body.bytes()
    }

    companion object {
        private const val WEB_API_KEY = "AIzaSyAO_FJ2SlqU8Q4STEHLGCilw_Y9_11qcW8"

        val web = YouTubeClient(
            name = "WEB", number = "1", version = "2.20260114.08.00",
            userAgent = "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/120.0.0.0 Safari/537.36",
            extraFields = mapOf("originalUrl" to "https://www.youtube.com", "platform" to "DESKTOP"),
            apiKey = WEB_API_KEY, usesPlaybackContext = true, sendsSignatureTimestamp = true,
        )

        val all: List<YouTubeClient> = listOf(
            YouTubeClient(
                name = "VISIONOS", number = "101", version = "0.1",
                userAgent = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Safari/605.1.15",
                extraFields = mapOf("osName" to "visionOS", "osVersion" to "1.3.21O771", "deviceMake" to "Apple", "deviceModel" to "RealityDevice14,1"),
                usesPlaybackContext = true,
            ),
            YouTubeClient(
                name = "ANDROID_VR", number = "28", version = "1.65.10",
                userAgent = "com.google.android.apps.youtube.vr.oculus/1.65.10 (Linux; U; Android 12L; eureka-user Build/SQ3A.220605.009.A1) gzip",
                androidSDKVersion = 32,
                extraFields = mapOf("osName" to "Android", "osVersion" to "12L", "deviceMake" to "Oculus", "deviceModel" to "Quest 3"),
                usesPlaybackContext = true,
            ),
            YouTubeClient(
                name = "ANDROID", number = "3", version = "21.02.35",
                userAgent = "com.google.android.youtube/21.02.35 (Linux; U; Android 11) gzip",
                androidSDKVersion = 30, extraFields = mapOf("osName" to "Android", "osVersion" to "11"), usesPlaybackContext = true,
            ),
            YouTubeClient(
                name = "TVHTML5_SIMPLY_EMBEDDED_PLAYER", number = "85", version = "2.0",
                userAgent = "Mozilla/5.0 (SMART-TV; LINUX; Tizen 6.0) AppleWebKit/538.1 (KHTML, like Gecko) Version/6.0 TV Safari/538.1",
                usesPlaybackContext = true, embedded = true,
            ),
            YouTubeClient(
                name = "IOS", number = "5", version = "21.02.3",
                userAgent = "com.google.ios.youtube/21.02.3 (iPhone16,2; U; CPU iOS 18_3_2 like Mac OS X;)",
                extraFields = mapOf("osName" to "iPhone", "osVersion" to "18.3.2.22D82", "deviceMake" to "Apple", "deviceModel" to "iPhone16,2"),
                usesPlaybackContext = true,
            ),
            YouTubeClient(
                name = "MWEB", number = "2", version = "2.20260115.01.00",
                userAgent = "Mozilla/5.0 (iPad; CPU OS 16_7_10 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/16.6 Mobile/15E148 Safari/604.1,gzip(gfe)",
                apiKey = WEB_API_KEY,
            ),
            web,
        )

        /** The web clients a BotGuard token vouches for, mobile web first. */
        val attesting: List<YouTubeClient> = listOf(
            YouTubeClient(
                name = "MWEB", number = "2", version = "2.20260115.01.00",
                userAgent = "Mozilla/5.0 (iPad; CPU OS 16_7_10 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/16.6 Mobile/15E148 Safari/604.1,gzip(gfe)",
                apiKey = WEB_API_KEY, usesPlaybackContext = true, sendsSignatureTimestamp = true, attested = true,
            ),
            web.copy(attested = true),
        )

        private const val ACCOUNT_AGENT = "Mozilla/5.0 (Windows NT 10.0; Win64; x64; rv:140.0) Gecko/20100101 Firefox/140.0"

        /** The web clients asked with the signed-in account, in order. */
        val account: List<YouTubeClient> = listOf(
            YouTubeClient(name = "WEB_REMIX", number = "67", version = "1.20260707.12.00", userAgent = ACCOUNT_AGENT,
                usesPlaybackContext = true, sendsSignatureTimestamp = true, needsStreamToken = true, host = "music.youtube.com"),
            YouTubeClient(name = "WEB_EMBEDDED_PLAYER", number = "56", version = "2.20260708.00.00", userAgent = ACCOUNT_AGENT,
                usesPlaybackContext = true, sendsSignatureTimestamp = true, embedded = true),
            YouTubeClient(name = "WEB_CREATOR", number = "62", version = "1.20260708.06.00", userAgent = ACCOUNT_AGENT,
                usesPlaybackContext = true, sendsSignatureTimestamp = true, needsStreamToken = true),
        )
    }
}
