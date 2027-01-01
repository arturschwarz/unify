package de.arturschwarz.unify.spotify

import de.arturschwarz.unify.core.ListeningHistory
import de.arturschwarz.unify.core.Music
import de.arturschwarz.unify.core.MusicKind
import de.arturschwarz.unify.core.Proto
import de.arturschwarz.unify.core.TrackList
import de.arturschwarz.unify.core.firstMatch
import de.arturschwarz.unify.core.folded
import de.arturschwarz.unify.core.formatSongCount
import de.arturschwarz.unify.core.hex
import de.arturschwarz.unify.core.int
import de.arturschwarz.unify.core.obj
import de.arturschwarz.unify.core.parseJSONObject
import de.arturschwarz.unify.core.proto
import de.arturschwarz.unify.core.str
import kotlinx.coroutines.async
import kotlinx.coroutines.awaitAll
import kotlinx.coroutines.coroutineScope
import kotlinx.serialization.Serializable
import org.json.JSONArray
import org.json.JSONObject
import java.util.Locale
import java.util.UUID
import java.util.concurrent.ConcurrentHashMap

/** The signed-in listener as Spotify shows them. */
@Serializable
data class SpotifyProfile(val username: String, val displayName: String? = null, val imageURL: String? = null)

/** What an artist's page shows, from Spotify. */
data class SpotifyArtistPage(
    val artist: Music,
    val monthlyListeners: Int? = null,
    val popular: List<Music> = emptyList(),
    val popularReleases: List<Music> = emptyList(),
    val albums: List<Music> = emptyList(),
    val singles: List<Music> = emptyList(),
)

/**
 * Spotify metadata over the Android client's spclient services: Extended Metadata, the Playlist4
 * rootlist and playlists, Collection v2 and search. Spotify supplies metadata only; audio is the
 * YouTube Music match.
 */
object SpotifyCatalog {
    private val cache = ConcurrentHashMap<String, Music>()

    // Library

    /** The account's playlists, in the rootlist's order. Folder markers and deleted lists are dropped. */
    suspend fun playlists(): List<Music> {
        val username = SpotifySession.requireUsername()
        val items = mutableListOf<Music>()
        var from = 0
        while (true) {
            val data = SpotifyHttp.authenticated("playlist/v2/user/$username/rootlist", listOf(
                "decorate" to "revision,attributes,length,owner,capabilities,status_code",
                "from" to "$from", "length" to "300",
            ), "Saved playlists")
            val page = SpotifyDecoding.rootlistPage(data)
            items += page.items
            from += page.rawCount
            if (!page.hasMore || page.rawCount == 0) break
        }
        return items.distinctBy { it.id }
    }

    /** Saved tracks (Collection v2 set `collection`), newest first, hydrated up to [limit]. */
    suspend fun likedSongs(limit: Int = 1000): TrackList {
        val username = SpotifySession.requireUsername()
        val saved = collection(username, "collection").filter { it.first.startsWith("spotify:track:") }
        return trackList(saved.take(limit), newestFirst = true)
    }

    /** Every saved track, as URIs only: which songs show a filled heart. */
    suspend fun likedTrackURIs(): Set<String> {
        val username = SpotifySession.requireUsername()
        return collection(username, "collection").map { it.first }.filter { it.startsWith("spotify:track:") }.toSet()
    }

    /** Saves a track to Liked Songs, or takes it out: one Collection v2 `WriteRequest`. */
    suspend fun setLiked(trackURI: String, liked: Boolean) {
        val username = SpotifySession.requireUsername()
        val uri = SpotifyIDs.canonical(trackURI)?.takeIf { it.startsWith("spotify:track:") }
            ?: throw SpotifyFailure("Only Spotify songs can be liked on Spotify.")
        SpotifyHttp.authenticated("collection/v2/write", operation = if (liked) "Like" else "Unlike",
            body = SpotifyCollectionWrite.body(username, uri, liked, System.currentTimeMillis()),
            contentType = "application/vnd.collection-v2.spotify.proto")
    }

    private suspend fun collection(username: String, set: String): List<Pair<String, Long?>> {
        val found = HashMap<String, Long>()
        val order = mutableListOf<String>()
        var token = ""
        val seen = HashSet<String>()
        while (true) {
            if (!seen.add(token)) throw SpotifyFailure("Spotify library pagination is stuck.")
            val body = proto {
                string(1, username)
                string(2, set)
                string(3, token)
                int(4, 300)
            }
            val data = SpotifyHttp.authenticated("collection/v2/paging", operation = "Saved items", body = body,
                contentType = "application/vnd.collection-v2.spotify.proto")
            val page = Proto.parse(data) ?: throw SpotifyFailure("Saved items: unreadable answer.")
            for (item in page.messages(1)) {
                val uri = item.text(1)?.let(SpotifyIDs::canonical) ?: continue
                if (item.number(3) == 1L) {
                    found.remove(uri)
                } else {
                    if (!found.containsKey(uri)) order.add(uri)
                    found[uri] = item.number(2) ?: 0
                }
            }
            token = page.text(2) ?: ""
            if (token.isEmpty()) break
        }
        return order.filter { found.containsKey(it) }.distinct()
            .sortedByDescending { found[it] ?: 0 }
            .map { uri -> uri to found[uri]?.takeIf { it > 0 }?.let { it * 1000 } }
    }

    /** [entries] with their metadata, in order and with duplicates; unknown tracks are left out. */
    private suspend fun trackList(entries: List<Pair<String, Long?>>, newestFirst: Boolean = false): TrackList {
        hydrate(entries.map { it.first })
        val tracks = mutableListOf<Music>()
        val added = mutableListOf<Long?>()
        for ((uri, date) in entries) {
            val music = cache[uri] ?: continue
            tracks.add(music)
            added.add(date)
        }
        return TrackList(tracks, added, newestFirst)
    }

    /** Every track of a playlist, in order and with duplicates, 100 rows per page. */
    suspend fun playlistTracks(uri: String): TrackList {
        val canonical = SpotifyIDs.canonical(uri)?.takeIf { it.startsWith("spotify:playlist:") }
            ?: throw SpotifyFailure("Invalid Spotify playlist.")
        val id = canonical.substringAfterLast(":")
        val entries = mutableListOf<Pair<String, Long?>>()
        var from = 0
        while (true) {
            val data = SpotifyHttp.authenticated("playlist/v2/playlist/$id", listOf(
                "from" to "$from", "length" to "100",
                "decorate" to "revision,attributes,length,owner,capabilities,status_code",
            ), "Spotify playlist")
            val page = SpotifyDecoding.playlistPage(data)
            entries += page.uris.zip(page.added)
            from += page.rawCount
            if (!page.hasMore || page.rawCount == 0 || from >= 10_000) break
        }
        return trackList(entries)
    }

    /** The listener's display name and picture, from the profile service the Android client reads. */
    suspend fun profile(): SpotifyProfile {
        val username = SpotifySession.requireUsername()
        val data = SpotifyHttp.authenticated("user-profile-view/v3/profile/$username", listOf(
            "playlist_limit" to "0", "artist_limit" to "0",
        ), "Spotify account profile", contentType = "application/json")
        return SpotifyDecoding.profile(parseJSONObject(data), username)
    }

    /** The first tracks of a playlist, enough to build a cover from their albums when it has no picture. */
    suspend fun playlistOpening(uri: String, count: Int = 12): List<Music> {
        val canonical = SpotifyIDs.canonical(uri)?.takeIf { it.startsWith("spotify:playlist:") }
            ?: throw SpotifyFailure("Invalid Spotify playlist.")
        val id = canonical.substringAfterLast(":")
        val data = SpotifyHttp.authenticated("playlist/v2/playlist/$id", listOf(
            "from" to "0", "length" to "$count", "decorate" to "revision,length",
        ), "Spotify playlist")
        return hydrate(SpotifyDecoding.playlistPage(data).uris)
    }

    // Playlist changes

    /**
     * Adds [trackURIs] at the end of one of the account's own playlists, in order and with duplicates,
     * as Playlist4 `ListChanges` on the playlist's current revision. A change based on a revision
     * another client has moved past (409) is read and sent again.
     */
    suspend fun addTracks(trackURIs: List<String>, playlistURI: String) {
        val operation = "Add to playlist"
        val username = SpotifySession.requireUsername()
        val canonical = SpotifyIDs.canonical(playlistURI)?.takeIf { it.startsWith("spotify:playlist:") }
            ?: throw SpotifyFailure("Invalid Spotify playlist.")
        val id = canonical.substringAfterLast(":")
        val uris = trackURIs.mapNotNull(SpotifyIDs::canonical).filter { it.startsWith("spotify:track:") }
        if (uris.isEmpty() || uris.size != trackURIs.size) throw SpotifyFailure("A Spotify playlist only takes songs from Spotify.")
        suspend fun send(chunk: List<String>) {
            val head = Proto.parse(SpotifyHttp.authenticated("playlist/v2/playlist/$id", listOf(
                "from" to "0", "length" to "0", "decorate" to "revision,length,owner",
            ), operation)) ?: throw SpotifyFailure("$operation: unreadable answer.")
            if (head.text(16) != null && head.text(16) != username) {
                throw SpotifyFailure("Songs can only be added to your own Spotify playlists.", 403)
            }
            val now = System.currentTimeMillis()
            val changes = SpotifyPlaylistChanges.listChanges(head.bytes(1), listOf(SpotifyPlaylistChanges.add(chunk, now)), username, now)
            SpotifyHttp.authenticated("playlist/v2/playlist/$id/changes", operation = operation, body = changes)
        }
        for (chunk in uris.chunked(SpotifyPlaylistChanges.ADD_LIMIT)) {
            try {
                send(chunk)
            } catch (failure: SpotifyFailure) {
                if (failure.status != 409) throw failure
                send(chunk)
            }
        }
    }

    // Search

    suspend fun search(query: String): List<Music> {
        val data = SpotifyHttp.authenticated("searchview/v3/search", listOf(
            "query" to query, "locale" to Locale.getDefault().toLanguageTag(),
            "entity_types" to "album,artist,playlist,track", "limit" to "20", "page_token" to "",
            "album_states" to "live,prerelease", "request_id" to UUID.randomUUID().toString().lowercase(),
            "timestamp" to "${System.currentTimeMillis()}",
        ), "Spotify search", contentType = "application/protobuf")
        return SpotifyDecoding.search(data)
    }

    // Artists and albums

    /**
     * The Spotify artist [name] stands for: the one credited under that name on [track], or else the
     * artist Spotify's search finds by that name, or by the first name of a credit such as "A, B".
     */
    suspend fun artistURI(name: String, track: String?): String? {
        val wanted = SpotifyDecoding.nameKey(name)
        val trackURI = track?.let(SpotifyIDs::canonical)?.takeIf { it.startsWith("spotify:track:") }
        if (trackURI != null) {
            val payload = extensions(listOf(trackURI to 10))[trackURI]
            val entity = payload?.let(Proto::parse)
            val credit = entity?.let { SpotifyDecoding.trackArtists(it) }?.firstOrNull { SpotifyDecoding.nameKey(it.second) == wanted }
            if (credit != null) return credit.first
        }
        val names = mutableListOf(name)
        ListeningHistory.firstCredit(name)?.let { if (SpotifyDecoding.nameKey(it) != wanted) names.add(it) }
        for (candidate in names) {
            val key = SpotifyDecoding.nameKey(candidate)
            search(candidate).firstOrNull { it.kind == MusicKind.artist && SpotifyDecoding.nameKey(it.title) == key }?.let { return it.id }
        }
        return null
    }

    /** An artist's page: their name and picture, their most played songs and their releases. */
    suspend fun artistPage(uri: String): SpotifyArtistPage = coroutineScope {
        val artistURI = SpotifyIDs.canonical(uri)?.takeIf { it.startsWith("spotify:artist:") }
            ?: throw SpotifyFailure("Invalid Spotify artist.")
        val metadata = async { extensions(listOf(artistURI to 8)) }
        val topPlayables = async { runCatching { extensions(listOf(artistURI to 169)) }.getOrNull() }
        val releases = async { runCatching { extensions(listOf(artistURI to 152)) }.getOrNull() }
        val listeners = async { runCatching { monthlyListeners(artistURI) }.getOrNull() }
        val entity = metadata.await()[artistURI]?.let(Proto::parse)
        val artist = entity?.let(SpotifyDecoding::artist) ?: throw SpotifyFailure("Spotify has no page for this artist.")
        val sections = SpotifyDecoding.artistSections(entity, Locale.getDefault().country)
        var popular = topPlayables.await()?.get(artistURI)?.let(Proto::parse)?.let(SpotifyDecoding::topPlayables) ?: emptyList()
        if (popular.isEmpty()) popular = sections.topTracks
        val popularReleases = releases.await()?.get(artistURI)?.let(Proto::parse)?.let(SpotifyDecoding::popularReleases) ?: emptyList()
        val wantedPopular = popular.take(10)
        val wantedReleases = popularReleases.take(12)
        val wantedAlbums = sections.albums.take(50)
        val wantedSingles = sections.singles.take(50)
        val known = hydrate(wantedPopular + wantedReleases + wantedAlbums + wantedSingles)
        val byURI = known.associateBy { it.id }
        fun pick(uris: List<String>) = uris.mapNotNull { byURI[it] }
        SpotifyArtistPage(
            artist = artist, monthlyListeners = listeners.await(), popular = pick(wantedPopular),
            popularReleases = pick(wantedReleases).map(SpotifyDecoding::release),
            albums = SpotifyDecoding.newestFirst(pick(wantedAlbums)).map(SpotifyDecoding::release),
            singles = SpotifyDecoding.newestFirst(pick(wantedSingles)).map(SpotifyDecoding::release),
        )
    }

    /** The songs of an album, disc by disc. */
    suspend fun albumTracks(uri: String): TrackList {
        val album = SpotifyIDs.canonical(uri)?.takeIf { it.startsWith("spotify:album:") } ?: throw SpotifyFailure("Invalid Spotify album.")
        val entity = extensions(listOf(album to 9))[album]?.let(Proto::parse) ?: throw SpotifyFailure("Spotify has no songs for this album.")
        return TrackList(hydrate(SpotifyDecoding.albumTrackURIs(entity)))
    }

    private suspend fun monthlyListeners(uri: String): Int? {
        val id = uri.substringAfterLast(":")
        val data = SpotifyHttp.authenticated("creatorabout/v0/artist/$id/about", listOf(
            "fields" to "artist,listenerCount,monthlyListenerRank,isVerified",
        ), "Spotify artist", contentType = "application/json")
        return SpotifyDecoding.monthlyListeners(parseJSONObject(data))
    }

    // Extended Metadata

    /** Tracks, albums and artists for [uris], in their order (duplicates kept); unknown ones are left out. */
    suspend fun hydrate(uris: List<String>): List<Music> {
        val valid = uris.mapNotNull(SpotifyIDs::canonical)
        val missing = valid.filter { !cache.containsKey(it) && SpotifyIDs.metadataKind(it) != null }.distinct()
        // Four batches at a time, as the Android client does.
        for (group in missing.chunked(40).chunked(4)) {
            coroutineScope {
                group.map { chunk -> async { fetchMetadata(chunk) } }.awaitAll().forEach { cache.putAll(it) }
            }
        }
        return valid.mapNotNull { cache[it] }
    }

    fun cached(uri: String): Music? = cache[uri]

    private suspend fun fetchMetadata(uris: List<String>): Map<String, Music> {
        val result = HashMap<String, Music>()
        for ((uri, payload) in extensions(uris.mapNotNull { uri -> SpotifyIDs.metadataKind(uri)?.let { uri to it } })) {
            val entity = Proto.parse(payload) ?: continue
            val music = when (SpotifyIDs.metadataKind(uri)) {
                8 -> SpotifyDecoding.artist(entity)
                9 -> SpotifyDecoding.album(entity)
                10 -> SpotifyDecoding.track(entity)
                else -> null
            }
            if (music != null) result[uri] = music
        }
        return result
    }

    /** The payload of each requested extension kind, by entity URI. One kind per URI in a request. */
    private suspend fun extensions(requests: List<Pair<String, Int>>): Map<String, ByteArray> {
        val body = proto {
            for ((uri, kind) in requests) {
                message(2) {
                    string(1, uri)
                    message(2) { int(1, kind) }
                }
            }
        }
        val data = SpotifyHttp.authenticated("extended-metadata/v0/extended-metadata", operation = "Spotify metadata", body = body)
        return SpotifyDecoding.metadataExtensions(data)
    }
}

/** Collection v2 `WriteRequest`: 1 username, 2 set, 3 items. `CollectionItem`: 1 uri, 2 added_at (seconds), 3 is_removed. */
object SpotifyCollectionWrite {
    fun body(username: String, uri: String, liked: Boolean, nowMillis: Long): ByteArray = proto {
        string(1, username)
        string(2, "collection")
        message(3) {
            string(1, uri)
            int(2, nowMillis / 1000)
            if (!liked) bool(3, true)
        }
    }
}

/**
 * Playlist4 changes, as the Android client posts them to `playlist/v2/playlist/{id}/changes`.
 * `ListChanges`: 1 base_revision, 2 deltas. `Delta`: 1 base_version, 2 ops, 4 info.
 * `Op`: 1 kind (2 = add), 2 add. `Add`: 2 items, 4 add_last. `Item`: 1 uri, 2 attributes (2 timestamp).
 */
object SpotifyPlaylistChanges {
    const val ADD_LIMIT = 100
    const val ADD_KIND = 2

    fun listChanges(revision: ByteArray?, ops: List<ByteArray>, username: String, nowMillis: Long): ByteArray = proto {
        revision?.let { bytes(1, it) }
        message(2) {
            revision?.let { bytes(1, it) }
            for (op in ops) bytes(2, op)
            message(4) {
                string(1, username)
                int(2, nowMillis)
            }
        }
    }

    /** Appends [uris] in their order, duplicates and all. */
    fun add(uris: List<String>, nowMillis: Long): ByteArray = proto {
        int(1, ADD_KIND)
        message(2) {
            for (uri in uris) {
                message(2) {
                    string(1, uri)
                    message(2) { int(2, nowMillis) }
                }
            }
            bool(4, true)
        }
    }
}

/** Decoders for the spclient messages, kept free of I/O so tests can feed them built messages. */
object SpotifyDecoding {
    data class Page(
        val items: List<Music> = emptyList(),
        val uris: List<String> = emptyList(),
        val added: List<Long?> = emptyList(),
        val rawCount: Int,
        val hasMore: Boolean,
    )

    fun rootlistPage(data: ByteArray): Page {
        val response = Proto.parse(data) ?: throw SpotifyFailure("Saved playlists: unreadable answer.")
        val contents = response.message(5)
        val items = contents?.messages(3) ?: emptyList()
        val metadata = contents?.messages(4) ?: emptyList()
        val music = mutableListOf<Music>()
        items.forEachIndexed { index, item ->
            val uri = item.text(1)?.let(SpotifyIDs::canonical)?.takeIf { it.startsWith("spotify:playlist:") } ?: return@forEachIndexed
            val info = metadata.getOrNull(index)
            val status = info?.signed(9) ?: 0
            if (status in 400..599) return@forEachIndexed
            val attributes = info?.message(2)
            val title = attributes?.text(1)?.ifEmpty { null } ?: "Playlist"
            music.add(Music(
                id = uri, title = title, subtitle = info?.number(3)?.let { formatSongCount(it.toInt()) } ?: "Playlist",
                kind = MusicKind.playlist, imageURL = playlistImage(attributes), note = attributes?.text(2) ?: "", owner = info?.text(5),
            ))
        }
        val from = contents?.number(1) ?: 0
        val total = response.number(2) ?: items.size.toLong()
        return Page(items = music, rawCount = items.size, hasMore = contents?.number(2) == 1L || from + items.size < total)
    }

    fun playlistPage(data: ByteArray): Page {
        val list = Proto.parse(data) ?: throw SpotifyFailure("Spotify playlist: unreadable answer.")
        val contents = list.message(5)
        val raw = contents?.messages(3) ?: emptyList()
        val tracks = raw.mapNotNull { item ->
            val uri = item.text(1)?.let(SpotifyIDs::canonical)?.takeIf { it.startsWith("spotify:track:") } ?: return@mapNotNull null
            val milliseconds = item.message(2)?.number(2) ?: 0
            uri to (if (milliseconds > 0) milliseconds else null)
        }
        val total = list.number(2) ?: raw.size.toLong()
        return Page(uris = tracks.map { it.first }, added = tracks.map { it.second }, rawCount = raw.size,
            hasMore = contents?.number(2) == 1L || (contents?.number(1) ?: 0) + raw.size < total)
    }

    /** The profile answer; field names differ between versions, so each known spelling is tried. */
    fun profile(response: JSONObject, username: String): SpotifyProfile {
        val json = response.obj("profile") ?: response
        val name = listOf("display_name", "displayName", "name").firstNotNullOfOrNull { json.str(it)?.trim()?.ifEmpty { null } }
        fun image(value: Any?): String? = when (value) {
            is String -> SpotifyIDs.artwork(value)
            is JSONObject -> listOf("url", "uri", "image_url").firstNotNullOfOrNull { SpotifyIDs.artwork(value.str(it)) }
            else -> null
        }
        val picture = listOf("image_url", "imageUrl", "avatar_url", "picture").firstNotNullOfOrNull { image(json.opt(it)) }
            ?: (json.opt("images") as? JSONArray)?.let { array -> (0 until array.length()).firstNotNullOfOrNull { image(array.opt(it)) } }
        return SpotifyProfile(username, name, picture)
    }

    fun playlistImage(attributes: Proto?): String? {
        attributes ?: return null
        attributes.messages(13).firstNotNullOfOrNull { SpotifyIDs.artwork(it.text(2)) }?.let { return it }
        val picture = attributes.bytes(3) ?: return null
        if (picture.size == 20) return SpotifyIDs.image(picture)
        return SpotifyIDs.artwork(picture.toString(Charsets.UTF_8))
    }

    /** Payloads by entity URI, for entities answered with status 0 or 200. */
    fun metadataExtensions(data: ByteArray): Map<String, ByteArray> {
        val result = HashMap<String, ByteArray>()
        val response = Proto.parse(data) ?: throw SpotifyFailure("Spotify metadata: unreadable answer.")
        for (array in response.messages(2)) {
            val provider = array.message(1)?.number(1) ?: 0
            if (provider != 0L && provider != 200L) continue
            for (entity in array.messages(3)) {
                val status = entity.message(1)?.number(1) ?: 0
                if (status != 0L && status != 200L) continue
                val uri = entity.text(2)?.let(SpotifyIDs::canonical) ?: continue
                val payload = entity.message(3)?.bytes(2) ?: continue
                result[uri] = payload
            }
        }
        return result
    }

    fun track(track: Proto): Music? {
        val uri = SpotifyIDs.uri("track", track.bytes(1)) ?: return null
        val title = track.text(2)?.takeIf { it.isNotEmpty() } ?: return null
        val album = track.message(3)?.let(::album)
        val artists = track.messages(4).mapNotNull { it.text(2) }.filter { it.isNotEmpty() }
        return Music(id = uri, title = title, subtitle = if (artists.isEmpty()) album?.subtitle ?: "" else artists.joinToString(", "),
            kind = MusicKind.track, imageURL = album?.imageURL, durationMs = maxOf(0, (track.signed(7) ?: 0).toInt()), album = album?.title ?: "")
    }

    fun album(album: Proto): Music? {
        val uri = SpotifyIDs.uri("album", album.bytes(1)) ?: return null
        val title = album.text(2)?.takeIf { it.isNotEmpty() } ?: return null
        val artists = album.messages(3).mapNotNull { it.text(2) }.joinToString(", ")
        val images = (album.message(17)?.messages(1) ?: emptyList()) + album.messages(9)
        val year = album.message(6)?.signed(1) ?: 0
        return Music(id = uri, title = title, subtitle = artists, kind = MusicKind.album, imageURL = largestImage(images),
            note = if (year > 0) "$year" else "")
    }

    fun artist(artist: Proto): Music? {
        val uri = SpotifyIDs.uri("artist", artist.bytes(1)) ?: return null
        val title = artist.text(2)?.takeIf { it.isNotEmpty() } ?: return null
        val images = artist.messages(17).flatMap { it.messages(1) } + artist.messages(11)
        return Music(id = uri, title = title, subtitle = "Artist", kind = MusicKind.artist, imageURL = largestImage(images))
    }

    /** The artists a `metadata.Track` credits, with their URIs. */
    fun trackArtists(track: Proto): List<Pair<String, String>> = track.messages(4).mapNotNull { artist ->
        val uri = SpotifyIDs.uri("artist", artist.bytes(1)) ?: return@mapNotNull null
        val name = artist.text(2)?.takeIf { it.isNotEmpty() } ?: return@mapNotNull null
        uri to name
    }

    data class ArtistSections(val topTracks: List<String> = emptyList(), val albums: List<String> = emptyList(), val singles: List<String> = emptyList())

    /** [region]'s top tracks where Spotify lists them, otherwise the first list it gives. */
    fun artistSections(artist: Proto, region: String?): ArtistSections {
        fun uris(items: List<Proto>, kind: String) = items.mapNotNull { SpotifyIDs.uri(kind, it.bytes(1)) }
        val countries = artist.messages(4)
        val top = countries.firstOrNull { it.text(1) != null && it.text(1)?.uppercase() == region?.uppercase() }
            ?: countries.firstOrNull { it.messages(2).isNotEmpty() }
        return ArtistSections(uris(top?.messages(2) ?: emptyList(), "track"),
            uris(artist.messages(5).flatMap { it.messages(1) }, "album"),
            uris(artist.messages(6).flatMap { it.messages(1) }, "album"))
    }

    /** `TopPlayables` (extension 169): 1 → 1 `track[]`, each 1 = a track URI. */
    fun topPlayables(payload: Proto): List<String> =
        (payload.message(1)?.messages(1) ?: emptyList()).mapNotNull { it.text(1)?.let(SpotifyIDs::canonical) }.filter { it.startsWith("spotify:track:") }

    /** `PopularReleases` (extension 152): 1 `release[]`, each 1 = an album URI. */
    fun popularReleases(payload: Proto): List<String> =
        payload.messages(1).mapNotNull { it.text(1)?.let(SpotifyIDs::canonical) }.filter { it.startsWith("spotify:album:") }

    /** The tracks of a `metadata.Album`: 11 `disc[]`, each 3 `track[]` with 1 = gid. */
    fun albumTrackURIs(album: Proto): List<String> = album.messages(11).flatMap { it.messages(3) }.mapNotNull { SpotifyIDs.uri("track", it.bytes(1)) }

    fun monthlyListeners(about: JSONObject): Int? = about.int("monthlyListeners")?.takeIf { it > 0 }

    /** Releases on an artist's page say when they came out rather than who made them. */
    fun release(album: Music): Music = if (album.note.isNotEmpty()) album.copy(subtitle = album.note) else album

    /** Albums by year, newest first; those of one year, and those without one (last), keep their order. */
    fun newestFirst(albums: List<Music>): List<Music> =
        albums.withIndex().sortedWith { a, b ->
            val x = a.value.note.toIntOrNull() ?: 0
            val y = b.value.note.toIntOrNull() ?: 0
            if (x == y) a.index.compareTo(b.index) else y.compareTo(x)
        }.map { it.value }

    /** Names as compared when looking for an artist: without case, accents or spaces around. */
    fun nameKey(name: String): String = name.trim().folded()

    private fun largestImage(images: List<Proto>): String? =
        images.sortedByDescending { it.signed(3) ?: 0 }.firstNotNullOfOrNull { SpotifyIDs.image(it.bytes(1)) }

    /** `MainViewResponse.hits`: tracks, albums, artists and playlists; video entries are left out. */
    fun search(data: ByteArray): List<Music> {
        val seen = HashSet<String>()
        val response = Proto.parse(data) ?: throw SpotifyFailure("Spotify search: unreadable answer.")
        return response.messages(1).mapNotNull { entity ->
            val uri = entity.text(1) ?: return@mapNotNull null
            val title = entity.text(2)?.takeIf { it.isNotEmpty() } ?: return@mapNotNull null
            val kind = when {
                uri.startsWith("spotify:artist:") -> MusicKind.artist
                uri.startsWith("spotify:track:") -> MusicKind.track
                uri.startsWith("spotify:album:") -> MusicKind.album
                uri.startsWith("spotify:playlist:") -> MusicKind.playlist
                else -> return@mapNotNull null
            }
            val track = if (kind == MusicKind.track) entity.message(5) else null
            track?.number(14)?.let { if (it in 3..4) return@mapNotNull null }
            val subtitle = when (kind) {
                MusicKind.track -> track?.messages(4)?.mapNotNull { it.text(2) }?.joinToString(", ") ?: ""
                MusicKind.album -> entity.message(6)?.texts(1)?.joinToString(", ") ?: ""
                MusicKind.playlist -> entity.message(7)?.number(3)?.let { formatSongCount(it.toInt()) } ?: ""
                MusicKind.artist -> "Artist"
            }
            if (!seen.add(uri)) return@mapNotNull null
            val seconds = (track?.message(18)?.number(1) ?: 0).coerceIn(0, 2_000_000)
            // The answer does not name a playlist's owner; its page counts the songs itself.
            Music(id = uri, title = title, subtitle = subtitle, kind = kind, imageURL = SpotifyIDs.artwork(entity.text(3)),
                durationMs = (seconds * 1000).toInt(), owner = if (kind == MusicKind.playlist) "" else null)
        }
    }
}

object SpotifyIDs {
    private const val BASE62 = "0123456789abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ"

    /** A 16-byte GID as a `spotify:{kind}:{22 base-62 characters}` URI. */
    fun uri(kind: String, gid: ByteArray?): String? {
        if (gid == null || gid.size != 16) return null
        var digits = gid.map { it.toInt() and 0xff }
        val text = StringBuilder()
        while (digits.any { it != 0 }) {
            var remainder = 0
            val quotient = mutableListOf<Int>()
            for (digit in digits) {
                val value = remainder * 256 + digit
                val q = value / 62
                remainder = value % 62
                if (!(quotient.isEmpty() && q == 0)) quotient.add(q)
            }
            text.append(BASE62[remainder])
            digits = quotient
        }
        val id = text.reverse().toString()
        return "spotify:$kind:" + "0".repeat(maxOf(0, 22 - id.length)) + id
    }

    /** `spotify:{track|album|artist|playlist}:{id}`, also from the old `spotify:user:…:playlist:…` form. */
    fun canonical(value: String): String? {
        val pieces = value.split(":")
        val (kind, id) = when {
            pieces.size == 3 && pieces[0] == "spotify" -> pieces[1] to pieces[2]
            pieces.size == 5 && pieces[0] == "spotify" && pieces[1] == "user" && pieces[3] == "playlist" -> "playlist" to pieces[4]
            else -> return null
        }
        if (kind !in setOf("track", "album", "artist", "playlist") || id.length !in 21..22 || !id.all { it in BASE62 }) return null
        return "spotify:$kind:$id"
    }

    fun metadataKind(uri: String): Int? = when {
        uri.startsWith("spotify:artist:") -> 8
        uri.startsWith("spotify:album:") -> 9
        uri.startsWith("spotify:track:") -> 10
        else -> null
    }

    /** Image ids name their size after an 8-character family: the same hash exists at the largest size. */
    fun largestImage(url: String?): String? {
        url ?: return null
        val largest = mapOf("ab67616d" to ("0000b273" to listOf("00004851", "00001e02")), "ab676161" to ("0000e5eb" to listOf("0000f178", "00005174")))
        val match = url.firstMatch("^https://i\\.scdn\\.co/image/([0-9a-f]{8})([0-9a-f]{8})([0-9a-f]{24})$")
        if (match != null) {
            val family = largest[match[1]]
            if (family != null && match[2] in family.second) return "https://i.scdn.co/image/${match[1]}${family.first}${match[3]}"
        }
        return url
    }

    /** `spotify:image:{hex}` or an address on Spotify's image hosts. */
    fun artwork(value: String?): String? {
        value ?: return null
        value.firstMatch("^spotify:image:([a-fA-F0-9]{40})$")?.let { return largestImage("https://i.scdn.co/image/${it[1].lowercase()}") }
        // The pictures of four albums, drawn as one.
        if (value.firstMatch("^spotify:mosaic:[0-9a-f]{40}(:[0-9a-f]{40}){3}$") != null) {
            return "https://mosaic.scdn.co/640/" + value.removePrefix("spotify:mosaic:").replace(":", "")
        }
        val host = runCatching { java.net.URI(value) }.getOrNull()?.takeIf { it.scheme == "https" }?.host ?: return null
        if (host != "i.scdn.co" && host != "mosaic.scdn.co" && !host.endsWith(".spotifycdn.com")) return null
        return largestImage(value)
    }

    fun image(fileID: ByteArray?): String? {
        if (fileID == null || fileID.size != 20) return null
        return "https://i.scdn.co/image/${fileID.hex}"
    }
}
