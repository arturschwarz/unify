// The catalogue requests, the anonymous visitor identity and the stream resolution follow Melo,
// which follows Resona (https://github.com/code-saksham-hash/Resona, MIT, Copyright (c) 2026 Code.Saksham).
package de.arturschwarz.unify.youtube

import android.util.Log
import de.arturschwarz.unify.core.Http
import de.arturschwarz.unify.core.HttpFailure
import de.arturschwarz.unify.core.Music
import de.arturschwarz.unify.core.Prefs
import de.arturschwarz.unify.core.Preferences
import de.arturschwarz.unify.core.YouTubeIDs
import de.arturschwarz.unify.core.appendingQuery
import de.arturschwarz.unify.core.bytes
import de.arturschwarz.unify.core.firstInJSON
import de.arturschwarz.unify.core.firstMatch
import de.arturschwarz.unify.core.obj
import de.arturschwarz.unify.core.parseJSONObject
import de.arturschwarz.unify.core.queryValue
import de.arturschwarz.unify.core.str
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Deferred
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.async
import kotlinx.coroutines.delay
import org.json.JSONObject
import java.net.URLDecoder
import java.net.URLEncoder
import java.util.Locale
import java.util.concurrent.ConcurrentHashMap

class YouTubeFailure(message: String, val status: String? = null) : Exception(message) {
    companion object {
        /** YouTube asks this connection to prove it is no bot: it refuses anonymous playback for any client. */
        const val BOT_CHECK = "BOT_CHECK"

        fun isBotCheck(reason: String): Boolean = reason.contains("not a bot", ignoreCase = true)

        /**
         * Why neither the anonymous clients nor the account could open a song. A proof-of-origin token that
         * could not be made is said as such: it is why the account's address could not be used.
         */
        fun explained(failure: YouTubeFailure, accountFailure: Exception): YouTubeFailure =
            if (accountFailure is PoTokenFailure) {
                YouTubeFailure("YouTube gives this song’s audio only with a proof-of-origin token, and Unify could not make one: ${accountFailure.message}",
                    failure.status)
            } else {
                YouTubeFailure("${failure.message} Your YouTube account could not open it either: ${accountFailure.message}", failure.status)
            }

        val refused: YouTubeFailure
            get() = YouTubeFailure("YouTube is refusing playback from this connection (“confirm you’re not a bot”). Try again later or on another network.", BOT_CHECK)
    }
}

/** The part of a YouTube video to stream: its sound, or its picture alone (for the large player). */
sealed class YouTubeMedia {
    data object Audio : YouTubeMedia()
    data class Video(val maxHeight: Int) : YouTubeMedia()

    val suffix: String get() = if (this == Audio) "" else "#video"

    /** The formats of a player answer that carry this part, best first. */
    fun formats(response: JSONObject): List<YouTubeFormat> = when (this) {
        Audio -> YouTubeParsing.preferredOrder(YouTubeParsing.audioFormats(response))
        is Video -> YouTubeParsing.preferredVideo(YouTubeParsing.videoFormats(response), maxHeight)
    }
}

/** A resolved address: valid for a few hours, and only with the user agent of the client that obtained it. */
data class YouTubeStream(
    val videoID: String,
    val url: String,
    val userAgent: String,
    val client: String,
    val contentLength: Long,
    val mimeType: String,
    val expiresAt: Long,
    /** What a web client's address is read with besides the user agent; for the account, its cookie. */
    val headers: Map<String, String> = emptyMap(),
)

/**
 * YouTube Music's catalogue through the anonymous InnerTube endpoints of music.youtube.com, and audio
 * and video streams through the player endpoint.
 */
object YouTubeMusic {
    const val BROWSER_AGENT = "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/120.0.0.0 Safari/537.36"
    const val MUSIC_CLIENT_VERSION = "1.20250101.01.00"
    private const val MUSIC_API_KEY = "AIzaSyC9XL3ZjWddXya6X74dJoCTL-WEYFDNX30"
    private const val SONGS_FILTER = "EgWKAQIIAWoKEAoQAxAEEAkQBQ%3D%3D"
    private const val VIDEOS_FILTER = "EgWKAQIQAWoKEAoQAxAEEAkQBQ%3D%3D"
    private const val PLAYLISTS_FILTER = "EgWKAQIoAWoKEAoQAxAEEAkQBQ%3D%3D"
    private const val VISITOR_KEY = "youtube.visitor"
    private const val ACCOUNT_TRACKS_KEY = "youtube.accountTracks"
    private const val TAG = "UnifyPlayback"

    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.IO)
    private val lock = Any()

    @Volatile private var visitor: String? = Prefs.string(VISITOR_KEY)
    private val streams = ConcurrentHashMap<String, YouTubeStream>()
    /** The latest player answers, one request each: the audio and the picture of a video share one. */
    private val answers = ConcurrentHashMap<String, Deferred<Pair<JSONObject, YouTubeClient>>>()
    private val musicVideoChecks = ConcurrentHashMap<String, Deferred<Boolean>>()
    /** Which videos have a music video, as far as asked. */
    private val musicVideos = ConcurrentHashMap<String, Boolean>()
    /** The token each attested answer's stream addresses carry, by video and client. */
    private val streamTokens = ConcurrentHashMap<String, String>()
    /** While YouTube refuses anonymous clients, the attested ones are asked first. */
    @Volatile private var attestFirstUntil = 0L
    @Volatile private var attestedVisitor: String? = null
    /** Audio addresses being resolved, so the player and the picture's loader share one resolution. */
    private val audioLoads = ConcurrentHashMap<String, Deferred<YouTubeStream>>()
    private val accountAnswers = ConcurrentHashMap<String, Deferred<AccountAnswer>>()
    /** Tracks that opened only with the account, asked that way first. */
    @Volatile private var accountTracks: List<String> = Prefs.string(ACCOUNT_TRACKS_KEY)?.split("\n")?.filter { it.isNotEmpty() } ?: emptyList()
    @Volatile private var playerScript: Triple<String, String, Long>? = null
    @Volatile private var blockedUntil = 0L
    @Volatile private var blockLength = 15_000L

    val language: String get() = Locale.getDefault().language.ifEmpty { "en" }
    val region: String get() = Locale.getDefault().country.takeIf { it.length == 2 }?.uppercase() ?: "US"

    private fun learnVisitor(response: JSONObject) {
        val token = response.obj("responseContext")?.str("visitorData") ?: return
        val decoded = runCatching { URLDecoder.decode(token, "UTF-8") }.getOrDefault(token)
        if (decoded == visitor) return
        visitor = decoded
        Prefs.setString(VISITOR_KEY, decoded)
    }

    private fun forgetVisitor() {
        visitor = null
        Prefs.remove(VISITOR_KEY)
    }

    // Catalogue

    /** Songs first, then official uploads of artists the songs already show, as YouTube Music does. */
    suspend fun search(query: String): List<Music> {
        val songs = musicRequest("search", JSONObject().put("query", query).put("params", SONGS_FILTER))
        val videos = runCatching { musicRequest("search", JSONObject().put("query", query).put("params", VIDEOS_FILTER)) }.getOrNull()
        val songRows = YouTubeParsing.trackRows(songs).distinctBy { it.id }
        return YouTubeParsing.mergeVideoUploads(songRows, videos?.let(YouTubeParsing::trackRows) ?: emptyList())
    }

    /** The public playlists a search for [query] finds. */
    suspend fun searchPlaylists(query: String): List<Music> =
        YouTubeParsing.playlistRows(musicRequest("search", JSONObject().put("query", query).put("params", PLAYLISTS_FILTER)))

    suspend fun searchArtistLinks(query: String): List<YouTubeParsing.ArtistLink> =
        YouTubeParsing.artistLinks(musicRequest("search", JSONObject().put("query", query).put("params", SONGS_FILTER)))

    suspend fun searchSongs(query: String): List<Music> =
        YouTubeParsing.trackRows(musicRequest("search", JSONObject().put("query", query).put("params", SONGS_FILTER)))

    suspend fun searchVideos(query: String): List<Music> =
        YouTubeParsing.trackRows(musicRequest("search", JSONObject().put("query", query).put("params", VIDEOS_FILTER)))

    /** Every track of a public playlist, following its continuations. */
    suspend fun playlist(playlistID: String, limit: Int = 5000): List<Music> {
        val id = playlistID.removePrefix("VL")
        val first = musicRequest("browse", JSONObject().put("browseId", "VL$id"))
        val tracks = YouTubeParsing.trackRows(first).toMutableList()
        if (tracks.isEmpty()) throw YouTubeFailure("This playlist is empty, private or unavailable.")
        val seen = HashSet<String>()
        var token = YouTubeParsing.continuation(first, preferShelf = true)
        while (token != null && seen.add(token) && tracks.size < limit) {
            val page = musicRequest("browse", JSONObject().put("continuation", token))
            val rows = YouTubeParsing.trackRows(page)
            if (rows.isEmpty()) break
            tracks += rows
            token = YouTubeParsing.continuation(page, preferShelf = false)
        }
        return tracks.take(limit)
    }

    /**
     * When YouTube Music refuses this connection (403 or 429), more requests only extend the block:
     * a fresh anonymous identity is tried once, then requests wait.
     */
    suspend fun musicRequest(endpoint: String, body: JSONObject, query: List<Pair<String, String>> = emptyList()): JSONObject {
        val wait = blockedUntil - System.currentTimeMillis()
        if (wait > 0) delay(minOf(wait, 5000))
        try {
            return musicRequestOnce(endpoint, body, query).also { blockLength = 15_000 }
        } catch (failure: YouTubeFailure) {
            if (failure.status != "403" && failure.status != "429") throw failure
            forgetVisitor()
            try {
                return musicRequestOnce(endpoint, body, query)
            } catch (again: YouTubeFailure) {
                if (again.status == "403" || again.status == "429") {
                    if (System.currentTimeMillis() >= blockedUntil) {
                        blockedUntil = System.currentTimeMillis() + blockLength
                        blockLength = minOf(blockLength * 2, 120_000)
                    }
                }
                throw again
            }
        }
    }

    private suspend fun musicRequestOnce(endpoint: String, body: JSONObject, query: List<Pair<String, String>>): JSONObject {
        val client = JSONObject().put("clientName", "WEB_REMIX").put("clientVersion", MUSIC_CLIENT_VERSION).put("hl", language).put("gl", region)
        visitor?.let { client.put("visitorData", it) }
        val payload = JSONObject(body.toString()).put("context", JSONObject().put("client", client))
        val headers = mutableMapOf(
            "Content-Type" to "application/json", "Origin" to "https://music.youtube.com", "Referer" to "https://music.youtube.com/",
            "User-Agent" to BROWSER_AGENT, "X-Goog-Api-Format-Version" to "1",
        )
        visitor?.let { headers["X-Goog-Visitor-Id"] = it }
        var url = "https://music.youtube.com/youtubei/v1/$endpoint?prettyPrint=false&key=$MUSIC_API_KEY"
        if (query.isNotEmpty()) url = url.appendingQuery(query)
        val data = try {
            Http.data(Http.request(url, "POST", headers, payload.bytes()), "YouTube Music").first
        } catch (failure: HttpFailure) {
            throw YouTubeFailure("YouTube Music answered ${failure.status?.toString() ?: "nothing"}.", failure.status?.toString())
        }
        val json = parseJSONObject(data)
        learnVisitor(json)
        return json
    }

    // Home, releases and artists

    /** YouTube Music's suggestions as it shows them to anyone. */
    suspend fun homeShelves(): List<HomeShelf> = homePages { body, query -> musicRequest("browse", body, query) }

    /** New albums, singles and music videos. */
    suspend fun newReleaseShelves(): List<HomeShelf> =
        YouTubeParsing.shelves(musicRequest("browse", JSONObject().put("browseId", "FEmusic_new_releases")))

    suspend fun artistPage(browseID: String, artist: String): ArtistPage =
        YouTubeParsing.artistPage(musicRequest("browse", JSONObject().put("browseId", browseID)), artist)

    /** The Home page and its next rows; [browse] sends a browse request with its body and query. */
    suspend fun homePages(browse: suspend (JSONObject, List<Pair<String, String>>) -> JSONObject): List<HomeShelf> {
        val first = browse(JSONObject().put("browseId", "FEmusic_home"), emptyList())
        var shelves = YouTubeParsing.shelves(first)
        YouTubeParsing.sectionContinuation(first)?.let { token ->
            runCatching { browse(JSONObject(), listOf("ctoken" to token, "continuation" to token, "type" to "next")) }.getOrNull()?.let {
                shelves = shelves + YouTubeParsing.shelves(it)
            }
        }
        return YouTubeParsing.merged(shelves)
    }

    /**
     * Whether [videoID] has a music video to show. Asked of `next` (the up-next list), which answers
     * anonymously. No answer is an error, not a "no", and is asked again next time.
     */
    suspend fun hasMusicVideo(videoID: String): Boolean {
        musicVideos[videoID]?.let { return it }
        val check = musicVideoChecks.getOrPut(videoID) {
            scope.async {
                val response = musicRequest("next", JSONObject().put("videoId", videoID))
                YouTubeParsing.hasMusicVideo(response, videoID) ?: throw YouTubeFailure("YouTube Music did not describe this video.")
            }
        }
        try {
            return check.await().also { musicVideos[videoID] = it }
        } finally {
            musicVideoChecks.remove(videoID, check)
        }
    }

    fun knownMusicVideo(videoID: String): Boolean? = musicVideos[videoID]

    // Streams

    fun forgetStream(videoID: String, media: YouTubeMedia = YouTubeMedia.Audio) {
        streams.remove(videoID + media.suffix)
        answers.remove(videoID)
        accountAnswers.remove(videoID)
    }

    /** The best AAC audio format of a video (or, for its picture, H.264 format), trying each client until one hands back a usable address. */
    suspend fun stream(videoID: String, media: YouTubeMedia = YouTubeMedia.Audio, excluding: Set<String> = emptySet()): YouTubeStream {
        val key = videoID + media.suffix
        if (excluding.isEmpty()) streams[key]?.let { if (it.expiresAt > System.currentTimeMillis() + 600_000) return it }
        if (media == YouTubeMedia.Audio && excluding.isEmpty()) {
            val load = synchronized(lock) {
                audioLoads[videoID] ?: scope.async { resolveStream(videoID, YouTubeMedia.Audio, emptySet()) }.also { audioLoads[videoID] = it }
            }
            try {
                return load.await()
            } finally {
                audioLoads.remove(videoID, load)
            }
        }
        return resolveStream(videoID, media, excluding)
    }

    private suspend fun resolveStream(videoID: String, media: YouTubeMedia, excluding: Set<String>): YouTubeStream {
        // Signed in, the audio is asked anonymously first, then with the account.
        val account = AccountAttempt()
        if (media == YouTubeMedia.Audio && YouTubeAccount.canPlay) {
            signedInStream(videoID, excluding, account)?.let {
                streams[videoID + media.suffix] = it
                return it
            }
        }
        return try {
            anonymousStream(videoID, media, excluding)
        } catch (failure: YouTubeFailure) {
            // Both routes failed: the reason names the account's too, which is often the one to fix.
            val accountFailure = account.failure
            if (excluding.isNotEmpty() || failure.status == YouTubeFailure.BOT_CHECK || accountFailure == null) throw failure
            throw YouTubeFailure.explained(failure, accountFailure)
        }
    }

    /** What stopped the account's route, when it was tried. */
    private class AccountAttempt {
        var failure: Exception? = null
    }

    private suspend fun anonymousStream(videoID: String, media: YouTubeMedia, excluding: Set<String>): YouTubeStream {
        val key = videoID + media.suffix
        // The picture takes the route the audio took.
        if (media != YouTubeMedia.Audio && YouTubeAccount.canPlay) {
            runCatching { stream(videoID) }
            if (videoID in accountTracks) {
                return accountStream(videoID, media, excluding).also { streams[key] = it }
            }
        }
        val clients = YouTubeClient.all.filter { it.name !in excluding }
        if (clients.isEmpty()) throw YouTubeFailure("No client could open this track.", "ALL_CLIENTS_EXCLUDED")
        var (response, client) = if (excluding.isEmpty()) answer(videoID) else resolve(videoID, clients, media)
        // The shared answer was chosen for its audio: another client may be needed for the picture.
        if (media != YouTubeMedia.Audio && media.formats(response).isEmpty()) {
            val other = resolve(videoID, clients, media)
            response = other.first
            client = other.second
        }
        open(response, client, videoID, media)?.let {
            streams[key] = it
            return it
        }
        // This client's formats could not be unlocked: the next client may hand back plain addresses.
        if (clients.size > 1) return stream(videoID, media, excluding + client.name)
        throw YouTubeFailure("No format could be opened.", "NO_FORMAT")
    }

    /** The address of the answer's best format that can be opened, or null when none can. */
    private suspend fun open(response: JSONObject, client: YouTubeClient, videoID: String, media: YouTubeMedia): YouTubeStream? {
        val formats = media.formats(response)
        if (formats.isEmpty()) throw YouTubeFailure("No playable format is available.", "NO_FORMAT")
        val needsSolving = client.attested || formats.any { it.url == null }
        val script = if (needsSolving) runCatching { solverScript(videoID) }.getOrNull() else null
        for (format in formats) {
            try {
                var address: String = if (format.url != null && !client.attested) {
                    format.url
                } else {
                    val scrambled = ScrambledAddress.from(format) ?: continue
                    val solutions = YouTubeSolver.solve(script ?: continue, listOfNotNull(scrambled.n), listOfNotNull(scrambled.signature))
                    scrambled.solved(solutions) ?: continue
                }
                if (client.attested) streamTokens[videoID + client.name]?.let { address = addingStreamToken(it, address) }
                val expires = address.queryValue("expire")?.toLongOrNull()?.let { it * 1000 } ?: (System.currentTimeMillis() + 5 * 3600_000)
                return YouTubeStream(videoID, address, client.userAgent, client.name, format.contentLength, format.mimeType, expires)
            } catch (cancelled: CancellationException) {
                throw cancelled
            } catch (error: Exception) {
                continue
            }
        }
        return null
    }

    /** The player answer for [videoID], asked once however many want it at the same time. */
    private suspend fun answer(videoID: String): Pair<JSONObject, YouTubeClient> {
        val request = synchronized(lock) {
            answers[videoID] ?: run {
                if (answers.size >= 4) answers.clear()
                scope.async { resolve(videoID, YouTubeClient.all, YouTubeMedia.Audio) }.also { answers[videoID] = it }
            }
        }
        try {
            return request.await()
        } catch (error: Exception) {
            answers.remove(videoID, request)
            throw error
        }
    }

    /**
     * A player answer from the anonymous clients, or, when YouTube puts its bot check on them, from a
     * web client vouched for by a proof-of-origin token.
     */
    private suspend fun resolve(videoID: String, clients: List<YouTubeClient>, media: YouTubeMedia): Pair<JSONObject, YouTubeClient> {
        if (!Prefs.bool(Preferences.PO_TOKENS)) return anonymous(videoID, clients, media)
        val attesting = YouTubeClient.attesting.filter { web -> clients.any { it.name == web.name } || clients.size == YouTubeClient.all.size }
        if (System.currentTimeMillis() < attestFirstUntil) runCatching { return attested(videoID, attesting, media) }
        try {
            return anonymous(videoID, clients, media)
        } catch (failure: YouTubeFailure) {
            if (failure.status != YouTubeFailure.BOT_CHECK) throw failure
            val answer = runCatching { attested(videoID, attesting, media) }.getOrNull() ?: throw failure
            attestFirstUntil = System.currentTimeMillis() + 1_800_000
            return answer
        }
    }

    private suspend fun attested(videoID: String, clients: List<YouTubeClient>, media: YouTubeMedia): Pair<JSONObject, YouTubeClient> {
        if (clients.isEmpty()) throw YouTubeFailure.refused
        val script = solverScript(videoID)
        val timestamp = signatureTimestamp(script)
        var identity = attestedVisitor ?: visitor
        if (identity == null) identity = mintVisitor()
        identity ?: throw YouTubeFailure.refused
        attestedVisitor = identity
        val tokens = PoTokens.pair(videoID, identity)
        var refusal = YouTubeFailure.refused
        for (client in clients) {
            val response = player(videoID, client, timestamp, identity, tokens.session)
            val playability = response.obj("playabilityStatus")
            if (playability?.str("status") == "OK" && media.formats(response).any { it.url != null || it.signatureCipher != null }) {
                streamTokens[videoID + client.name] = tokens.video
                return response to client
            }
            val reason = playability?.str("reason") ?: "No stream address for ${client.name}."
            if (!YouTubeFailure.isBotCheck(reason)) refusal = YouTubeFailure(reason, playability?.str("status"))
        }
        // The identity may be what is refused: the next attempt starts with another.
        attestedVisitor = null
        throw refusal
    }

    fun addingStreamToken(token: String, address: String): String {
        val encoded = URLEncoder.encode(token, "UTF-8").replace("+", "%20")
        return address + (if (address.contains("?")) "&" else "?") + "pot=" + encoded
    }

    private suspend fun anonymous(videoID: String, clients: List<YouTubeClient>, media: YouTubeMedia): Pair<JSONObject, YouTubeClient> {
        val initial = visitor
        try {
            return playerWithFallback(videoID, clients, media)
        } catch (failure: YouTubeFailure) {
            if (failure.status == YouTubeFailure.BOT_CHECK) throw failure
            // A gated first pass usually hands back a fresh identity: retry the chain once with it.
            var fresh = if (visitor != initial) visitor else null
            if (fresh == null) mintVisitor()?.let { if (it != initial) fresh = it }
            fresh ?: throw failure
            visitor = fresh
            return playerWithFallback(videoID, clients, media)
        }
    }

    // With the account

    /** The CDN refused an anonymous address while signed in: this track is asked with the account. */
    fun askWithAccount(videoID: String) {
        if (YouTubeAccount.canPlay) rememberAccountTrack(videoID)
    }

    /** The headers a web client's stream is read with: the page it plays on, and the account's cookie. */
    fun mediaHeaders(client: String, cookie: String): Map<String, String> {
        val page = when (client) {
            "WEB_REMIX" -> "https://music.youtube.com"
            "MWEB" -> "https://m.youtube.com"
            "WEB_CREATOR" -> "https://studio.youtube.com"
            else -> "https://www.youtube.com"
        }
        return mapOf("Accept" to "*/*", "Accept-Language" to "$language-$region,$language;q=0.9", "Origin" to page, "Referer" to "$page/", "Cookie" to cookie)
    }

    private fun rememberAccountTrack(videoID: String) {
        if (videoID in accountTracks) return
        accountTracks = accountTracks.takeLast(499) + videoID
        Prefs.setString(ACCOUNT_TRACKS_KEY, accountTracks.joinToString("\n"))
    }

    /**
     * The first anonymous client's stream, or the account's. Null when neither could, for the ordinary
     * clients to try; a bot check refused by both ends here, since the others would be refused too.
     */
    private suspend fun signedInStream(videoID: String, excluding: Set<String>, account: AccountAttempt): YouTubeStream? {
        var anonymousRefusal: YouTubeFailure? = null
        val first = YouTubeClient.all[0]
        if (first.name !in excluding && videoID !in accountTracks) {
            val request = scope.async { playerWithFallback(videoID, listOf(first), YouTubeMedia.Audio) }
            answers[videoID] = request
            try {
                val (response, client) = request.await()
                open(response, client, videoID, YouTubeMedia.Audio)?.let { return it }
            } catch (cancelled: CancellationException) {
                throw cancelled
            } catch (error: Exception) {
                answers.remove(videoID)
                anonymousRefusal = error as? YouTubeFailure
            }
        }
        try {
            val stream = accountStream(videoID, YouTubeMedia.Audio, excluding)
            rememberAccountTrack(videoID)
            return stream
        } catch (cancelled: CancellationException) {
            throw cancelled
        } catch (error: Exception) {
            Log.i(TAG, "account playback failed: ${error.message}")
            account.failure = error
            if (anonymousRefusal?.status == YouTubeFailure.BOT_CHECK) {
                throw YouTubeFailure("${YouTubeFailure.refused.message} Your account did not help: ${error.message}", YouTubeFailure.BOT_CHECK)
            }
            return null
        }
    }

    /** A player answer for the signed-in listener, with what its addresses need to be used. */
    private class AccountAnswer(val response: JSONObject, val client: YouTubeClient, val cookie: String, val script: String,
                                val identity: String?, val streamToken: String?)

    private suspend fun accountStream(videoID: String, media: YouTubeMedia, excluding: Set<String>): YouTubeStream {
        val answer = accountAnswer(videoID, excluding)
        val client = answer.client
        val format = media.formats(answer.response).firstOrNull { ScrambledAddress.from(it) != null }
            ?: throw YouTubeFailure("${client.name} gave no address for this track.", "NO_FORMAT")
        val scrambled = ScrambledAddress.from(format)!!
        val solutions = YouTubeSolver.solve(answer.script, listOfNotNull(scrambled.n), listOfNotNull(scrambled.signature))
        var address = scrambled.solved(solutions) ?: throw YouTubeFailure("The address could not be unscrambled.")
        if (client.needsStreamToken) {
            var token = answer.streamToken
            if (token == null && answer.identity != null) {
                token = PoTokens.pair(videoID, answer.identity, YouTubeAccount.pageCookie).video
            }
            token?.let { address = addingStreamToken(it, address) }
        }
        // The account's cookie goes to YouTube's media servers only.
        val host = runCatching { java.net.URI(address) }.getOrNull()
        if (host?.scheme != "https" || host.host?.endsWith(".googlevideo.com") != true) {
            throw YouTubeFailure("The stream address is not one of YouTube's media servers.")
        }
        val expires = address.queryValue("expire")?.toLongOrNull()?.let { it * 1000 } ?: (System.currentTimeMillis() + 5 * 3600_000)
        Log.i(TAG, "account ${client.name}: ${if (media == YouTubeMedia.Audio) "audio" else "picture"} address, signature ${scrambled.signature != null}, n ${scrambled.n != null}, token ${client.needsStreamToken}")
        return YouTubeStream(videoID, address, client.userAgent, client.name, format.contentLength, format.mimeType, expires,
            mediaHeaders(client.name, answer.cookie))
    }

    /** The first of the account's clients that opens the track, asked once however many want it. */
    private suspend fun accountAnswer(videoID: String, excluding: Set<String>): AccountAnswer {
        if (excluding.isNotEmpty()) return askAccount(videoID, excluding)
        val request = synchronized(lock) {
            accountAnswers[videoID] ?: run {
                if (accountAnswers.size >= 4) accountAnswers.clear()
                scope.async { askAccount(videoID, excluding) }.also { accountAnswers[videoID] = it }
            }
        }
        try {
            return request.await()
        } catch (error: Exception) {
            accountAnswers.remove(videoID, request)
            throw error
        }
    }

    private suspend fun askAccount(videoID: String, excluding: Set<String>): AccountAnswer {
        val script = solverScript(videoID)
        val timestamp = signatureTimestamp(script)
        var identity = YouTubeAccount.visitorData ?: visitor
        if (identity == null) identity = mintVisitor()
        var last: Exception = YouTubeFailure("No client could open this track with your account.")
        // The web clients' request carries the visitor-bound token, and the stream addresses the
        // video-bound one minted with it. Without the first, YouTube serves an address only for about
        // the first minute of the media.
        var tokens: PoTokens.Pair? = null
        var minted = false
        for (client in YouTubeClient.account) {
            if (client.name in excluding) continue
            try {
                if (client.needsStreamToken && !minted && identity != null) {
                    minted = true
                    try {
                        tokens = PoTokens.pair(videoID, identity, YouTubeAccount.pageCookie)
                    } catch (cancelled: CancellationException) {
                        throw cancelled
                    } catch (error: Exception) {
                        Log.i(TAG, "account: no proof-of-origin token: ${error.message}")
                    }
                }
                val token = if (client.needsStreamToken) tokens else null
                val (response, cookie) = YouTubeAccount.player(videoID, client, timestamp, identity, token?.session)
                val status = response.obj("playabilityStatus")
                val formats = YouTubeMedia.Audio.formats(response).filter { ScrambledAddress.from(it) != null }
                Log.i(TAG, "account ${client.name}: ${status?.str("status") ?: "?"} ${status?.str("reason") ?: ""}, ${formats.size} audio formats, request token ${token != null}")
                if (status?.str("status") != "OK" || formats.isEmpty()) {
                    throw YouTubeFailure(status?.str("reason") ?: "${client.name} gave no audio address.", status?.str("status"))
                }
                return AccountAnswer(response, client, cookie, script, identity, token?.video)
            } catch (cancelled: CancellationException) {
                throw cancelled
            } catch (error: Exception) {
                last = error
            }
        }
        throw last
    }

    /** After the CDN refused an address, the anonymous identity that obtained it is the likely cause. */
    suspend fun renewIdentity() {
        forgetVisitor()
        mintVisitor()?.let {
            visitor = it
            Prefs.setString(VISITOR_KEY, it)
        }
    }

    private suspend fun playerWithFallback(videoID: String, clients: List<YouTubeClient>, media: YouTubeMedia): Pair<JSONObject, YouTubeClient> {
        var status = "UNKNOWN"
        var reason = "No client answered."
        var timestamp: Int? = null
        var timestampLoaded = false
        var botChecks = 0
        for (client in clients) {
            if (client.sendsSignatureTimestamp && !timestampLoaded) {
                timestampLoaded = true
                timestamp = runCatching { signatureTimestamp(solverScript(videoID, learn = true)) }.getOrNull()
            }
            val response = try {
                player(videoID, client, timestamp)
            } catch (cancelled: CancellationException) {
                throw cancelled
            } catch (error: Exception) {
                reason = error.message ?: reason
                continue
            }
            learnVisitor(response)
            val playability = response.obj("playabilityStatus")
            val current = playability?.str("status") ?: ""
            val playable = media.formats(response).any { it.url != null || it.signatureCipher != null }
            if (current == "OK" && playable) return response to client
            status = current.ifEmpty { "UNKNOWN" }
            reason = if (current == "OK") "YouTube gave no audio address without a proof-of-origin token."
            else playability?.str("reason") ?: reason
            if (YouTubeFailure.isBotCheck(reason)) {
                botChecks++
                // The other clients get the same answer: asking them all would only prolong it.
                if (botChecks == 3) throw YouTubeFailure.refused
            }
        }
        throw if (botChecks > 0) YouTubeFailure.refused else YouTubeFailure(reason, status)
    }

    private suspend fun player(videoID: String, client: YouTubeClient, timestamp: Int?, visitorData: String? = null, poToken: String? = null): JSONObject {
        val identity = visitorData ?: visitor
        val headers = mutableMapOf(
            "Content-Type" to "application/json", "User-Agent" to client.userAgent,
            "X-YouTube-Client-Name" to client.number, "X-YouTube-Client-Version" to client.version,
            "Origin" to "https://www.youtube.com", "Referer" to "https://www.youtube.com/",
        )
        identity?.let { headers["X-Goog-Visitor-Id"] = it }
        val body = client.playerBody(videoID, timestamp, identity, poToken)
        return parseJSONObject(Http.data(Http.request(client.playerURL, "POST", headers, body), "YouTube player").first)
    }

    private fun signatureTimestamp(script: String): Int? =
        script.firstMatch("(?:signatureTimestamp|sts)\\s*[=:]\\s*(\\d{5,6})")?.get(1)?.toIntOrNull()

    /** The player script in the variant the solver handles: the page names whichever variant it was served. */
    fun solverVariant(path: String): String? =
        path.firstMatch("^/s/player/([a-zA-Z0-9_-]+)/")?.let { "/s/player/${it[1]}/player_ias.vflset/en_GB/base.js" }

    /** The player script, read again an hour after the page naming it was last read. [learn] keeps the page's visitor identity. */
    private suspend fun solverScript(videoID: String, learn: Boolean = false): String {
        playerScript?.let { if (System.currentTimeMillis() - it.third < 3_600_000) return it.second }
        val page = "https://www.youtube.com/watch?v=$videoID"
        val html = Http.data(Http.request(page, headers = mapOf("User-Agent" to BROWSER_AGENT)), "YouTube page").first.toString(Charsets.UTF_8)
        if (learn) html.firstMatch("\"VISITOR_DATA\":\"([^\"]+)\"")?.get(1)?.let {
            visitor = it
            Prefs.setString(VISITOR_KEY, it)
        }
        val served = html.firstMatch("\"jsUrl\"\\s*:\\s*\"(/s/player/[^\"]+base\\.js)\"")?.get(1)
            ?: html.firstMatch("(/s/player/[a-f0-9]+/player_ias\\.vflset/[^\"]+base\\.js)")?.get(1)
        val path = served?.let(::solverVariant) ?: throw YouTubeFailure("The player script address was not found.")
        playerScript?.let {
            if (it.first == path) {
                playerScript = Triple(path, it.second, System.currentTimeMillis())
                return it.second
            }
        }
        val script = Http.data(Http.request("https://www.youtube.com$path", headers = mapOf("User-Agent" to BROWSER_AGENT)), "YouTube player script")
            .first.toString(Charsets.UTF_8)
        playerScript = Triple(path, script, System.currentTimeMillis())
        return script
    }

    private suspend fun mintVisitor(): String? {
        val body = JSONObject().put("context", JSONObject().put("client", JSONObject()
            .put("clientName", "WEB").put("clientVersion", YouTubeClient.web.version).put("hl", "en").put("gl", "US")))
        val request = Http.request("https://www.youtube.com/youtubei/v1/visitor_id?prettyPrint=false", "POST",
            mapOf("Content-Type" to "application/json", "User-Agent" to YouTubeClient.web.userAgent), body.bytes())
        val json = runCatching { parseJSONObject(Http.data(request, "YouTube identity").first) }.getOrNull() ?: return null
        return json.obj("responseContext")?.str("visitorData")?.let { runCatching { URLDecoder.decode(it, "UTF-8") }.getOrDefault(it) }
    }
}
