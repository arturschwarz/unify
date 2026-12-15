package de.arturschwarz.unify.soundcloud

import android.util.Base64
import de.arturschwarz.unify.core.Http
import de.arturschwarz.unify.core.Music
import de.arturschwarz.unify.core.MusicKind
import de.arturschwarz.unify.core.Prefs
import de.arturschwarz.unify.core.SoundCloudIDs
import de.arturschwarz.unify.core.TrackList
import de.arturschwarz.unify.core.Vault
import de.arturschwarz.unify.core.appendingQuery
import de.arturschwarz.unify.core.bool
import de.arturschwarz.unify.core.firstMatch
import de.arturschwarz.unify.core.formatSongCount
import de.arturschwarz.unify.core.int
import de.arturschwarz.unify.core.json
import de.arturschwarz.unify.core.long
import de.arturschwarz.unify.core.obj
import de.arturschwarz.unify.core.objects
import de.arturschwarz.unify.core.parseJSONArray
import de.arturschwarz.unify.core.parseJSONObject
import de.arturschwarz.unify.core.percentEncoded
import de.arturschwarz.unify.core.str
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import kotlinx.serialization.Serializable
import org.json.JSONArray
import org.json.JSONObject
import java.time.Instant
import java.util.concurrent.ConcurrentHashMap

class SoundCloudFailure(message: String, val status: Int? = null) : Exception(message)

/** The SoundCloud account signed in, as its profile shows it. */
@Serializable
data class SoundCloudAccountInfo(val id: Long, val name: String, val permalink: String = "", val photoURL: String? = null)

/** A SoundCloud session: the short-lived access token and the long-lived refresh token that renews it. */
data class SoundCloudSession(val token: String, val refreshToken: String? = null, val expiresAt: Long? = null) {
    /** Renewed a minute early, so a request never leaves with a token about to run out. */
    fun expiresSoon(now: Long = System.currentTimeMillis()): Boolean = expiresAt != null && now >= expiresAt - 60_000
}

/** A playable address for a track: a plain file or an HLS playlist, valid for a few minutes. */
data class SoundCloudStream(val url: String, val hls: Boolean, val mimeType: String)

/**
 * SoundCloud's catalogue through the API its website uses (`api-v2.soundcloud.com`), with the public
 * client id the website's scripts carry. Signed in, the account's token goes along; a token that
 * cannot be renewed signs the account out and requests go on anonymously.
 */
object SoundCloud {
    private const val API_HOST = "api-v2.soundcloud.com"
    private const val TOKEN_URL = "https://secure.soundcloud.com/oauth/token"
    private const val BROWSER_AGENT = "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/120.0.0.0 Safari/537.36"
    private const val CLIENT_ID_KEY = "soundcloud.clientID"
    private const val VAULT_ACCOUNT = "soundcloud.account"

    @Volatile private var clientID: String? = null
    @Volatile private var session: SoundCloudSession? = null
    @Volatile private var info: SoundCloudAccountInfo? = null
    @Volatile private var loaded = false
    private val tracks = ConcurrentHashMap<Long, JSONObject>()
    private val renewal = Mutex()

    private fun load() {
        if (loaded) return
        loaded = true
        clientID = Prefs.string(CLIENT_ID_KEY)
        val saved = Vault.loadJSON(VAULT_ACCOUNT) ?: return
        val token = saved.str("token") ?: return
        val expires = saved.long("expires")?.takeIf { it > 0 }
        session = SoundCloudSession(token, saved.str("refresh"), expires)
        val id = saved.long("id")
        if (id != null && id > 0) {
            info = SoundCloudAccountInfo(id, saved.str("name") ?: "SoundCloud", saved.str("permalink") ?: "", saved.str("photo"))
        }
    }

    val signedIn: Boolean get() = load().let { session != null }
    val account: SoundCloudAccountInfo? get() = load().let { info }

    // Catalogue

    suspend fun searchTracks(query: String, limit: Int = 30): List<Music> =
        page(api("search/tracks", listOf("q" to query, "limit" to "$limit"))).first.map { it.first }

    /** A playlist or album with every track, in order. Only the first rows come in full; the rest are ids read in batches. */
    suspend fun playlist(id: Long): List<Music> {
        val json = get(api("playlists/$id", listOf("representation" to "full")))
        val rows = json.objects("tracks")
        val ids = rows.mapNotNull { it.long("id") }.filter { it > 0 }
        val full = HashMap<Long, JSONObject>()
        for (row in rows) if (row.has("title")) row.long("id")?.let { full[it] = row }
        val missing = ids.filter { !full.containsKey(it) }
        for (batch in missing.chunked(50)) {
            for (item in getArray(api("tracks", listOf("ids" to batch.joinToString(","))))) item.long("id")?.let { full[it] = item }
        }
        full.values.forEach(::remember)
        return ids.mapNotNull { full[it]?.let(SoundCloudParsing::track) }
    }

    // Account

    /** Checks [token] with the account's profile, then keeps it with [refreshToken]. */
    suspend fun connect(token: String, refreshToken: String?): SoundCloudAccountInfo {
        load()
        if (!isTokenText(token)) throw SoundCloudFailure("SoundCloud did not open a session.")
        val json = parseJSONObject(fetch(api("me", emptyList()), explicitToken = token))
        val id = json.long("id")?.takeIf { it > 0 } ?: throw SoundCloudFailure("SoundCloud did not open a session.")
        val account = SoundCloudAccountInfo(id, json.str("username") ?: json.str("full_name") ?: "SoundCloud", json.str("permalink") ?: "",
            SoundCloudParsing.largestImage(json.str("avatar_url")))
        info = account
        store(SoundCloudSession(token, refreshToken?.takeIf(::isTokenText), SoundCloudParsing.tokenExpiry(token)))
        tracks.clear()
        return account
    }

    fun signOut() {
        session = null
        info = null
        loaded = true
        tracks.clear()
        Vault.delete(VAULT_ACCOUNT)
    }

    private fun store(value: SoundCloudSession) {
        session = value
        Vault.saveJSON(json(
            "token" to value.token, "refresh" to (value.refreshToken ?: ""), "expires" to (value.expiresAt ?: 0L),
            "id" to (info?.id ?: 0L), "name" to (info?.name ?: ""), "permalink" to (info?.permalink ?: ""), "photo" to (info?.photoURL ?: ""),
        ), VAULT_ACCOUNT)
    }

    /** The signed-in account's liked tracks, newest first, with when each was liked. */
    suspend fun likes(limit: Int = 2000): TrackList {
        val account = account ?: throw SoundCloudFailure("Sign in to SoundCloud first.")
        val all = allPages(api("users/${account.id}/track_likes", listOf("limit" to "200")), limit).filter { it.first.kind == MusicKind.track }
        return TrackList(all.map { it.first }, all.map { it.second }, newestFirst = true)
    }

    /** The ids of every liked track: which songs show a filled heart. */
    suspend fun likedTrackIDs(): Set<Long> = likes(5000).tracks.mapNotNull { it.id.removePrefix(SoundCloudIDs.TRACK).toLongOrNull() }.toSet()

    /** Likes a track or takes the like back, as the website's heart does. */
    suspend fun setLiked(trackID: Long, liked: Boolean) {
        val account = account ?: throw SoundCloudFailure("Sign in to SoundCloud first.")
        fetch(api("users/${account.id}/track_likes/$trackID", emptyList()), method = if (liked) "PUT" else "DELETE")
    }

    /** Playlists and albums the account made or liked, as its library shows them. */
    suspend fun libraryPlaylists(): List<Music> {
        val account = account ?: throw SoundCloudFailure("Sign in to SoundCloud first.")
        val library = try {
            allPages(api("me/library/all", listOf("limit" to "100")), 500).map { it.first }
        } catch (cancelled: CancellationException) {
            throw cancelled
        } catch (error: Exception) {
            page(api("users/${account.id}/playlists", listOf("limit" to "100"))).first.map { it.first }
        }
        return library.filter { it.kind == MusicKind.playlist }.distinctBy { it.id }
    }

    /**
     * Adds [trackIDs] at the end of one of the account's own playlists. Like the website, it sends the
     * playlist's whole list of tracks back with the new ones after them. Nothing is sent unless
     * SoundCloud gave every track the playlist has, so none can be lost.
     */
    suspend fun add(trackIDs: List<Long>, playlistID: Long) {
        val account = account ?: throw SoundCloudFailure("Sign in to SoundCloud first.")
        val json = get(api("playlists/$playlistID", emptyList()))
        if (json.obj("user")?.long("id") != account.id) throw SoundCloudFailure("Songs can only be added to your own SoundCloud playlists.", 403)
        val current = json.objects("tracks").mapNotNull { it.long("id") }.filter { it > 0 }
        if (current.size != (json.int("track_count") ?: current.size)) {
            throw SoundCloudFailure("SoundCloud did not give the whole playlist, so it was left as it is.")
        }
        fetch(api("playlists/$playlistID", emptyList()), method = "PUT", body = SoundCloudParsing.playlistUpdate(current + trackIDs))
    }

    private suspend fun allPages(first: String, limit: Int): List<Pair<Music, Long?>> {
        val items = mutableListOf<Pair<Music, Long?>>()
        var current = page(first)
        val seen = HashSet<String>()
        while (true) {
            items += current.first
            val next = current.second
            if (items.size >= limit || next == null || !seen.add(next) || current.first.isEmpty()) break
            if (java.net.URI(next).host != API_HOST) break
            current = page(next)
        }
        return items.take(limit)
    }

    // Streams

    /** A plain MP3 first (it seeks and starts fastest), then unencrypted HLS. Encrypted copies and previews are never used. */
    suspend fun stream(trackID: Long): SoundCloudStream {
        val json = trackJSON(trackID)
        if (json.str("policy") == "BLOCK") throw SoundCloudFailure("This SoundCloud track is not available in your country.")
        if (json.bool("streamable") == false) throw SoundCloudFailure("This SoundCloud track cannot be streamed.")
        val candidates = json.obj("media")?.objects("transcodings") ?: emptyList()
        val chosen = SoundCloudParsing.preferredTranscodings(candidates)
        if (chosen.isEmpty()) {
            val snipped = candidates.isNotEmpty() && candidates.all { it.bool("snipped") == true }
            throw SoundCloudFailure(if (snipped || json.str("policy") == "SNIP") "SoundCloud only offers a preview of this track."
            else "SoundCloud has no stream of this track that Unify can play.")
        }
        var last: Exception? = null
        for (transcoding in chosen) {
            try {
                var address = transcoding.str("url") ?: continue
                json.str("track_authorization")?.let { address = address.appendingQuery(listOf("track_authorization" to it)) }
                val url = get(address).str("url") ?: continue
                val format = transcoding.obj("format")
                return SoundCloudStream(url, format?.str("protocol") == "hls", format?.str("mime_type") ?: "")
            } catch (cancelled: CancellationException) {
                throw cancelled
            } catch (error: Exception) {
                last = error
            }
        }
        throw last ?: SoundCloudFailure("The audio of this SoundCloud track could not be opened.")
    }

    fun forget(trackID: Long) {
        tracks.remove(trackID)
    }

    private suspend fun trackJSON(id: Long): JSONObject {
        tracks[id]?.let { if (it.has("media")) return it }
        return get(api("tracks/$id", emptyList())).also(::remember)
    }

    private fun remember(json: JSONObject) {
        val id = json.long("id") ?: return
        if (id > 0 && json.has("media")) tracks[id] = json
    }

    // Requests

    private fun api(path: String, query: List<Pair<String, String>>): String {
        val url = "https://$API_HOST/$path"
        return if (query.isEmpty()) url else url.appendingQuery(query)
    }

    private suspend fun page(url: String): Pair<List<Pair<Music, Long?>>, String?> {
        val json = get(url.appendingQuery(listOf("linked_partitioning" to "1")))
        val items = json.objects("collection").mapNotNull { row ->
            // Profile and library lists wrap each entity with what kind of post it is.
            val entity = row.obj("track") ?: row.obj("playlist") ?: row.obj("system_playlist") ?: row
            if (entity.str("kind") == "track") remember(entity)
            SoundCloudParsing.item(entity)?.let { it to SoundCloudParsing.addedDate(row) }
        }.distinctBy { it.first.id }
        val next = json.str("next_href")?.takeIf { it.startsWith("https://") }
        return items to next
    }

    private suspend fun get(url: String): JSONObject = parseJSONObject(fetch(url))

    private suspend fun getArray(url: String): List<JSONObject> = parseJSONArray(fetch(url))?.objects() ?: emptyList()

    private fun JSONArray.objects(): List<JSONObject> = (0 until length()).mapNotNull { opt(it) as? JSONObject }

    /**
     * Sends the request with the current client id, and with a fresh one if SoundCloud refused it. A
     * refused access token is renewed once with the refresh token; a session that cannot be renewed is
     * over, and the request goes on anonymously. [explicitToken] is a token being checked.
     */
    private suspend fun fetch(url: String, explicitToken: String? = null, method: String = "GET", body: ByteArray? = null): ByteArray {
        load()
        var refreshed = false
        var renewed = false
        var auth: String? = explicitToken ?: currentToken()
        while (true) {
            val id = clientID(refresh = refreshed)
            val headers = mutableMapOf("User-Agent" to BROWSER_AGENT, "Accept" to "application/json",
                "Origin" to "https://soundcloud.com", "Referer" to "https://soundcloud.com/")
            auth?.let { headers["Authorization"] = "OAuth $it" }
            if (body != null) headers["Content-Type"] = "application/json"
            val (status, data, _) = Http.raw(Http.request(url.appendingQuery(listOf("client_id" to id)), method, headers, body), "SoundCloud")
            if (status in 200..299) return data
            if (status == 401 && auth != null) {
                if (explicitToken != null) throw SoundCloudFailure("SoundCloud did not accept this sign-in.", 401)
                if (!renewed) {
                    renewed = true
                    auth = renew(auth)
                    continue
                }
            }
            if ((status == 401 || status == 403) && !refreshed) {
                refreshed = true
                continue
            }
            if (status == 401 && auth != null) {
                auth = null
                continue
            }
            throw SoundCloudFailure(when (status) {
                404 -> "SoundCloud does not have this anymore."
                429 -> "SoundCloud asks to try again later."
                else -> "SoundCloud answered $status."
            }, status)
        }
    }

    /** The access token to send, renewed first when it has run out. A renewal that fails for want of a network sends the old one. */
    private suspend fun currentToken(): String? {
        val current = session ?: return null
        if (current.refreshToken == null || !current.expiresSoon()) return current.token
        return runCatching { renew(current.token) }.getOrNull() ?: session?.token
    }

    /** A new pair from the refresh token. The account is signed out only when the refresh token itself is refused (400/401), never on a network failure. */
    private suspend fun renew(rejected: String): String? = renewal.withLock {
        val current = session ?: return@withLock null
        if (current.token != rejected) return@withLock current.token
        val refresh = current.refreshToken
        if (refresh == null) {
            signOut()
            return@withLock null
        }
        val client = SoundCloudParsing.tokenClaims(current.token)?.str("client_id") ?: clientID(refresh = false)
        val form = "client_id=${client.percentEncoded()}&grant_type=refresh_token&refresh_token=${refresh.percentEncoded()}"
        val (status, data, _) = Http.raw(Http.request(TOKEN_URL, "POST", mapOf(
            "Content-Type" to "application/x-www-form-urlencoded", "User-Agent" to BROWSER_AGENT, "Accept" to "application/json",
            "Origin" to "https://soundcloud.com", "Referer" to "https://soundcloud.com/",
        ), form.toByteArray()), "SoundCloud session")
        if (status == 400 || status == 401) {
            signOut()
            return@withLock null
        }
        if (status !in 200..299) throw SoundCloudFailure("SoundCloud did not renew the session ($status).", status)
        var fresh = SoundCloudParsing.tokenAnswer(parseJSONObject(data))
        if (fresh.refreshToken == null) fresh = fresh.copy(refreshToken = refresh)
        store(fresh)
        fresh.token
    }

    /** The website's public client id, read from its scripts once and kept until SoundCloud refuses it. */
    private suspend fun clientID(refresh: Boolean): String {
        if (!refresh) clientID?.let { return it }
        val html = Http.data(Http.request("https://soundcloud.com/", headers = mapOf("User-Agent" to BROWSER_AGENT)), "SoundCloud").first.toString(Charsets.UTF_8)
        val scripts = Regex("<script[^>]+src=\"(https://a-v2\\.sndcdn\\.com/assets/[^\"]+\\.js)\"").findAll(html).map { it.groupValues[1] }.toList()
        // The id is in one of the last bundles; reading from the end finds it in one or two requests.
        for (script in scripts.reversed()) {
            val text = runCatching { Http.data(Http.request(script, headers = mapOf("User-Agent" to BROWSER_AGENT)), "SoundCloud script").first }
                .getOrNull()?.toString(Charsets.UTF_8) ?: continue
            val found = SoundCloudParsing.clientID(text) ?: continue
            clientID = found
            Prefs.setString(CLIENT_ID_KEY, found)
            return found
        }
        throw SoundCloudFailure("SoundCloud could not be reached.")
    }

    private fun isTokenText(text: String): Boolean = text.isNotEmpty() && text.all { it.code in 0x21..0x7e }
}

object SoundCloudParsing {
    fun clientID(script: String): String? = script.firstMatch("client_id\\s*[:=]\\s*\"?([0-9A-Za-z]{32})\\b")?.get(1)

    /** Plain MP3 first, then HLS (AAC, then Opus, then MP3); never an encrypted copy or a preview. */
    fun preferredTranscodings(transcodings: List<JSONObject>): List<JSONObject> {
        fun protocol(item: JSONObject) = item.obj("format")?.str("protocol") ?: ""
        fun mime(item: JSONObject) = item.obj("format")?.str("mime_type") ?: ""
        fun rank(item: JSONObject) = when {
            protocol(item) == "progressive" -> 0
            mime(item).startsWith("audio/mp4") -> 1
            mime(item).contains("opus") -> 2
            else -> 3
        }
        return transcodings
            .filter { (it.str("url") ?: "").startsWith("https://") && it.bool("snipped") != true }
            .filter { protocol(it) == "progressive" || protocol(it) == "hls" }
            // Opus in HLS comes in Ogg segments, which the player's HLS reader does not take.
            .filter { !(protocol(it) == "hls" && mime(it).contains("opus")) }
            .withIndex().sortedWith(compareBy<IndexedValue<JSONObject>> { rank(it.value) }.thenBy { it.index }).map { it.value }
    }

    /** When a list row put its entity there (epoch ms). A row that is the entity itself carries the upload's date. */
    fun addedDate(row: JSONObject): Long? {
        if (!row.has("track") && !row.has("playlist")) return null
        val text = row.str("created_at") ?: return null
        return runCatching { Instant.parse(text).toEpochMilli() }.getOrNull()
    }

    fun item(json: JSONObject): Music? = when (json.str("kind")) {
        "track" -> track(json)
        "playlist", "system-playlist" -> playlist(json)
        else -> null
    }

    fun track(json: JSONObject): Music? {
        val id = json.long("id")?.takeIf { it > 0 } ?: return null
        val title = json.str("title") ?: return null
        val user = json.obj("user")
        val publisher = json.obj("publisher_metadata")
        val artist = publisher?.str("artist") ?: user?.str("username") ?: ""
        val duration = json.int("full_duration")?.takeIf { it > 0 } ?: json.int("duration") ?: 0
        return Music(id = "${SoundCloudIDs.TRACK}$id", title = title, subtitle = artist, kind = MusicKind.track,
            imageURL = largestImage(json.str("artwork_url") ?: user?.str("avatar_url")), durationMs = duration,
            album = publisher?.str("album_title") ?: "")
    }

    fun playlist(json: JSONObject): Music? {
        val id = json.long("id")?.takeIf { it > 0 } ?: return null
        val count = json.int("track_count") ?: 0
        return Music(id = "${SoundCloudIDs.PLAYLIST}$id", title = json.str("title") ?: "Playlist", subtitle = json.obj("user")?.str("username") ?: "",
            kind = MusicKind.playlist, imageURL = largestImage(json.str("artwork_url")), note = if (count > 0) formatSongCount(count) else "",
            owner = json.obj("user")?.long("id")?.toString())
    }

    /** The body of `PUT playlists/{id}` that sets a playlist's tracks, in order. */
    fun playlistUpdate(tracks: List<Long>): ByteArray =
        JSONObject().put("playlist", JSONObject().put("tracks", JSONArray(tracks))).toString().toByteArray()

    /** SoundCloud serves a 100 px picture by default; the same address with `t500x500` is the large one. */
    fun largestImage(url: String?): String? = url?.takeIf { it.startsWith("https://") }?.replace("-large.", "-t500x500.")

    /** The claims of a JWT access token, or null when the token is opaque. */
    fun tokenClaims(token: String): JSONObject? {
        val parts = token.split(".")
        if (parts.size != 3) return null
        return runCatching { parseJSONObject(Base64.decode(parts[1], Base64.URL_SAFE or Base64.NO_PADDING or Base64.NO_WRAP)) }.getOrNull()
    }

    fun tokenExpiry(token: String): Long? = tokenClaims(token)?.long("exp")?.takeIf { it > 0 }?.let { it * 1000 }

    /** The answer of `secure.soundcloud.com/oauth/token`: a new access token, often a new refresh token. */
    fun tokenAnswer(json: JSONObject, now: Long = System.currentTimeMillis()): SoundCloudSession {
        val token = json.str("access_token") ?: throw SoundCloudFailure("SoundCloud did not renew the session.")
        val lifetime = json.long("expires_in")?.takeIf { it > 0 }?.let { now + it * 1000 }
        return SoundCloudSession(token, json.str("refresh_token"), lifetime ?: tokenExpiry(token))
    }
}
