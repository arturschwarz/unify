package de.arturschwarz.unify.youtube

import de.arturschwarz.unify.core.Http
import de.arturschwarz.unify.core.Music
import de.arturschwarz.unify.core.Vault
import de.arturschwarz.unify.core.YouTubeIDs
import de.arturschwarz.unify.core.appendingQuery
import de.arturschwarz.unify.core.bytes
import de.arturschwarz.unify.core.firstInJSON
import de.arturschwarz.unify.core.json
import de.arturschwarz.unify.core.obj
import de.arturschwarz.unify.core.parseJSONObject
import de.arturschwarz.unify.core.str
import kotlinx.coroutines.delay
import okhttp3.Response
import org.json.JSONArray
import org.json.JSONObject
import java.security.MessageDigest

/** What the web client sends for a signed-in user: its cookies and the identities read from the page. */
data class YouTubeCredential(val cookie: String, val visitorData: String? = null, val dataSyncID: String? = null) {
    val sapisid: String? get() = cookieValue(cookie, "SAPISID") ?: cookieValue(cookie, "__Secure-3PAPISID")
}

/**
 * The Google account signed in to YouTube Music, for its library playlists and for the audio of tracks
 * YouTube refuses to play anonymously. The cookies come from Google's own sign-in page, opened in a
 * web view, and are kept in the vault. Catalogue and video requests never use them.
 */
object YouTubeAccount {
    private const val VAULT_ACCOUNT = "youtube.account"
    private const val ORIGIN = "https://music.youtube.com"

    @Volatile private var credential: YouTubeCredential? = null
    @Volatile var info: YouTubeAccountInfo? = null
        private set
    @Volatile private var loaded = false

    private fun load() {
        if (loaded) return
        loaded = true
        val saved = Vault.loadJSON(VAULT_ACCOUNT) ?: return
        val cookie = saved.str("cookie") ?: return
        credential = YouTubeCredential(cookie, saved.str("visitorData"), saved.str("dataSyncId"))
        info = YouTubeAccountInfo(saved.str("name") ?: "YouTube Music", saved.str("handle") ?: "", saved.str("photo"))
    }

    val signedIn: Boolean get() = load().let { credential != null }

    /** Whether the session can be sent with a player request. */
    val canPlay: Boolean get() = load().let { credential?.sapisid != null }
    val visitorData: String? get() = load().let { credential?.visitorData }
    /** The account's cookies, for the signed-in page that mints proof-of-origin tokens. */
    val pageCookie: String? get() = load().let { credential?.cookie }
    val accountInfo: YouTubeAccountInfo? get() = load().let { info }

    /** A player answer for the signed-in listener, and the cookie the stream address must be read with. */
    suspend fun player(videoID: String, client: YouTubeClient, signatureTimestamp: Int?, visitorData: String?, poToken: String? = null): Pair<JSONObject, String> {
        load()
        val credential = credential
        val sapisid = credential?.sapisid ?: throw YouTubeFailure("Connect a Google account first.", "401")
        val origin = "https://${client.host}"
        val cookie = playbackCookie(credential.cookie, YouTubeMusic.language, YouTubeMusic.region)
        val headers = mutableMapOf(
            "Content-Type" to "application/json", "User-Agent" to client.userAgent, "Cookie" to cookie,
            "Authorization" to sapisidHash(sapisid, origin, System.currentTimeMillis() / 1000),
            "X-Goog-AuthUser" to "0", "Origin" to origin, "X-Origin" to origin, "Referer" to "$origin/",
            "X-Goog-Api-Format-Version" to "1", "X-YouTube-Client-Name" to client.number, "X-YouTube-Client-Version" to client.version,
            "Accept-Language" to "${YouTubeMusic.language}-${YouTubeMusic.region},${YouTubeMusic.language};q=0.9",
        )
        visitorData?.let { headers["X-Goog-Visitor-Id"] = it }
        val url = "$origin/youtubei/v1/player?prettyPrint=false"
        val body = client.playerBody(videoID, signatureTimestamp, visitorData, poToken)
        val (status, data, response) = Http.raw(Http.request(url, "POST", headers, body), "YouTube player")
        keepRotatedCookies(response, credential)
        if (status !in 200..299) {
            throw YouTubeFailure(if (status == 401) "Google closed the session. Connect the account again." else "YouTube answered $status.", "$status")
        }
        return parseJSONObject(data) to cookie
    }

    /** Google rotates some cookies on its answers: the stored ones follow. */
    private fun keepRotatedCookies(response: Response, sent: YouTubeCredential) {
        if (credential != sent) return
        val setCookies = response.headers("Set-Cookie")
        if (setCookies.isEmpty()) return
        val merged = mergeCookies(sent.cookie, setCookies)
        if (merged != sent.cookie) save(sent.copy(cookie = merged), null)
    }

    /**
     * Checks the cookies with the account menu, then keeps them. The identities read from the page can
     * be refused (403) while the cookies alone open the account: those are tried without them.
     */
    suspend fun connect(cookie: String, visitorData: String?, dataSyncID: String?): YouTubeAccountInfo {
        val full = YouTubeCredential(cookie, visitorData?.ifEmpty { null }, dataSyncID?.ifEmpty { null })
        val candidates = listOf(full, YouTubeCredential(cookie, full.visitorData), YouTubeCredential(cookie)).distinct()
        var refused: Exception? = null
        for (candidate in candidates) {
            for (round in 0 until 2) {
                try {
                    val response = request("account/account_menu", JSONObject(), explicit = candidate)
                    val account = YouTubeParsing.accountMenu(response) ?: throw YouTubeFailure("Google did not open a YouTube Music session.")
                    info = account
                    save(candidate, account)
                    return account
                } catch (failure: YouTubeFailure) {
                    if (failure.status != "403") throw failure
                    refused = failure
                    // A session Google has just opened can be refused for a few seconds.
                    if (round == 0) delay(2500)
                }
            }
        }
        throw refused ?: YouTubeFailure("Google did not open a YouTube Music session.")
    }

    fun signOut() {
        credential = null
        info = null
        loaded = true
        Vault.delete(VAULT_ACCOUNT)
    }

    private fun save(value: YouTubeCredential, account: YouTubeAccountInfo?) {
        credential = value
        loaded = true
        if (account != null) info = account
        Vault.saveJSON(json(
            "cookie" to value.cookie, "visitorData" to (value.visitorData ?: ""), "dataSyncId" to (value.dataSyncID ?: ""),
            "name" to (info?.name ?: ""), "handle" to (info?.handle ?: ""), "photo" to (info?.photoURL ?: ""),
        ), VAULT_ACCOUNT)
    }

    // Library

    /** Playlists of the library: the account's own, the ones it saved, and Liked Music. */
    suspend fun libraryPlaylists(): List<Music> {
        val first = request("browse", JSONObject().put("browseId", "FEmusic_liked_playlists"))
        val playlists = YouTubeParsing.libraryPlaylists(first).toMutableList()
        val seen = HashSet<String>()
        var token = YouTubeParsing.continuation(first, preferShelf = false)
        var pages = 0
        while (token != null && seen.add(token) && pages < 20) {
            pages++
            val page = request("browse", JSONObject().put("continuation", token))
            val rows = YouTubeParsing.libraryPlaylists(page)
            if (rows.isEmpty()) break
            playlists += rows
            token = YouTubeParsing.continuation(page, preferShelf = false)
        }
        return playlists.distinctBy { it.id }
    }

    /** A playlist as the account sees it, private ones included. */
    suspend fun playlist(playlistID: String, limit: Int = 5000): List<Music> {
        val bare = playlistID.removePrefix(YouTubeIDs.PLAYLIST).removePrefix("VL")
        val first = request("browse", JSONObject().put("browseId", "VL$bare"))
        // The page can also hold a shelf of suggestions: only the playlist's own shelf is read.
        val shelf = firstInJSON(first) { it.obj("musicPlaylistShelfRenderer") }
        val rows = YouTubeParsing.trackRows(shelf ?: first).toMutableList()
        val seen = HashSet<String>()
        var token = YouTubeParsing.continuation(first, preferShelf = true)
        while (token != null && seen.add(token) && rows.size < limit) {
            val page = request("browse", JSONObject().put("continuation", token))
            val more = YouTubeParsing.trackRows(page)
            if (more.isEmpty()) break
            rows += more
            token = YouTubeParsing.continuation(page, preferShelf = false)
        }
        return rows.take(limit)
    }

    /** The suggestions YouTube Music makes for the signed-in listener. */
    suspend fun homeShelves(): List<HomeShelf> = YouTubeMusic.homePages { body, query -> request("browse", body, query) }

    // Likes

    /** The videos of Liked Music: which songs show a filled heart. */
    suspend fun likedVideoIDs(): Set<String> =
        playlist("LM").map { it.id }.filter { it.startsWith(YouTubeIDs.TRACK) }.map { it.removePrefix(YouTubeIDs.TRACK) }.toSet()

    /** Likes a video, which puts it in Liked Music, or takes the like back, as the web client's heart does. */
    suspend fun setLiked(videoID: String, liked: Boolean) {
        request(if (liked) "like/like" else "like/removelike", JSONObject().put("target", JSONObject().put("videoId", videoID)))
    }

    // Adding to playlists

    /** The playlists [videoIDs] can be saved to, with whether each already holds them all. */
    suspend fun addOptions(videoIDs: List<String>): List<YouTubePlaylistOption> =
        YouTubeParsing.addToPlaylistOptions(request("playlist/get_add_to_playlist", JSONObject().put("videoIds", JSONArray(videoIDs))))

    /** Adds [videoIDs] at the end of one of the account's playlists, in order. */
    suspend fun add(videoIDs: List<String>, playlistID: String) {
        val answer = request("browse/edit_playlist", YouTubeParsing.addToPlaylistBody(videoIDs, playlistID))
        if (answer.str("status") != "STATUS_SUCCEEDED") {
            throw YouTubeFailure("YouTube Music did not add the songs. They may be in the playlist already.")
        }
    }

    // Requests

    suspend fun request(endpoint: String, body: JSONObject, query: List<Pair<String, String>> = emptyList(),
                        explicit: YouTubeCredential? = null): JSONObject {
        load()
        val credential = explicit ?: credential ?: throw YouTubeFailure("Connect a Google account first.", "401")
        val sapisid = credential.sapisid ?: throw YouTubeFailure("The Google session is incomplete. Connect the account again.", "401")
        val client = JSONObject().put("clientName", "WEB_REMIX").put("clientVersion", YouTubeMusic.MUSIC_CLIENT_VERSION)
            .put("hl", YouTubeMusic.language).put("gl", YouTubeMusic.region)
        credential.visitorData?.let { client.put("visitorData", it) }
        val context = JSONObject().put("client", client)
        val delegated = delegatedPageID(credential.dataSyncID)
        delegated?.let { context.put("user", JSONObject().put("onBehalfOfUser", it)) }
        val payload = JSONObject(body.toString()).put("context", context)
        val headers = mutableMapOf(
            "Content-Type" to "application/json", "Cookie" to credential.cookie,
            "Authorization" to sapisidHash(sapisid, ORIGIN, System.currentTimeMillis() / 1000),
            "X-Goog-AuthUser" to "0", "Origin" to ORIGIN, "X-Origin" to ORIGIN, "Referer" to "$ORIGIN/",
            "User-Agent" to YouTubeMusic.BROWSER_AGENT, "X-Goog-Api-Format-Version" to "1",
            "X-YouTube-Client-Name" to "67", "X-YouTube-Client-Version" to YouTubeMusic.MUSIC_CLIENT_VERSION,
        )
        credential.visitorData?.let { headers["X-Goog-Visitor-Id"] = it }
        var url = "$ORIGIN/youtubei/v1/$endpoint?prettyPrint=false"
        if (query.isNotEmpty()) url = url.appendingQuery(query)
        val (status, data, response) = Http.raw(Http.request(url, "POST", headers, payload.bytes()), "YouTube Music")
        if (explicit == null) keepRotatedCookies(response, credential)
        if (status == 401) throw YouTubeFailure("Google closed the session. Connect the account again.", "401")
        if (status !in 200..299) {
            // A brand-account delegation that is refused: once more as the main account.
            if (status == 403 && delegated != null && explicit == null) {
                save(YouTubeCredential(credential.cookie, credential.visitorData), null)
                return request(endpoint, body, query)
            }
            throw YouTubeFailure("YouTube Music answered $status.", "$status")
        }
        return parseJSONObject(data)
    }
}

/** The `Authorization` value of the web client: SHA-1 of "seconds SAPISID origin", in hexadecimal. */
fun sapisidHash(sapisid: String, origin: String, now: Long): String {
    val digest = MessageDigest.getInstance("SHA-1").digest("$now $sapisid $origin".toByteArray())
    return "SAPISIDHASH ${now}_" + digest.joinToString("") { "%02x".format(it.toInt() and 0xff) }
}

fun cookieValue(cookie: String, name: String): String? =
    cookie.split(";").map { it.trim() }.firstOrNull { it.startsWith("$name=") }?.removePrefix("$name=")?.ifEmpty { null }

/** `Set-Cookie` values applied to a `Cookie` header: new values replace old ones, expired cookies are removed. */
fun mergeCookies(cookie: String, setCookies: List<String>): String {
    val values = LinkedHashMap<String, String>()
    for (part in cookie.split(";").map { it.trim() }) {
        if (!part.contains("=")) continue
        values[part.substringBefore("=")] = part.substringAfter("=")
    }
    for (header in setCookies) {
        val pair = header.split(";", limit = 2).first().trim()
        if (!pair.contains("=")) continue
        val name = pair.substringBefore("=")
        val value = pair.substringAfter("=")
        val attributes = header.split(";").drop(1).map { it.trim().lowercase() }
        val expired = value.isEmpty() || attributes.any { it == "max-age=0" || it.startsWith("max-age=-") } ||
            attributes.any { it.startsWith("expires=") && it.contains("1970") }
        if (expired) values.remove(name) else values[name] = value
    }
    return values.entries.joinToString("; ") { "${it.key}=${it.value}" }
}

/** [cookie] with its `PREF` cookie asking for the app's language and region. */
fun playbackCookie(cookie: String, language: String, region: String): String {
    val parts = cookie.split(";").map { it.trim() }.filter { it.isNotEmpty() }.toMutableList()
    val index = parts.indexOfFirst { it.startsWith("PREF=") }
    val preferences = (if (index >= 0) parts[index].removePrefix("PREF=").split("&") else emptyList())
        .filter { !it.startsWith("hl=") && !it.startsWith("gl=") && it.isNotEmpty() }
    val pref = "PREF=" + (preferences + listOf("hl=$language", "gl=$region")).joinToString("&")
    if (index >= 0) parts[index] = pref else parts.add(pref)
    return parts.joinToString("; ")
}

/** The page id of a brand account: `DATASYNC_ID` reads "pageId||accountId" for a brand account. */
fun delegatedPageID(dataSyncID: String?): String? {
    val parts = dataSyncID?.split("||") ?: return null
    if (parts.size < 2 || parts[0].isEmpty() || parts[1].isEmpty()) return null
    return parts[0]
}
