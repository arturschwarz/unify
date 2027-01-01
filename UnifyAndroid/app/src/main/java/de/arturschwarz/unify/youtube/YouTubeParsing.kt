package de.arturschwarz.unify.youtube

import de.arturschwarz.unify.core.Music
import de.arturschwarz.unify.core.MusicKind
import de.arturschwarz.unify.core.YouTubeIDs
import de.arturschwarz.unify.core.firstInJSON
import de.arturschwarz.unify.core.int
import de.arturschwarz.unify.core.long
import de.arturschwarz.unify.core.matchesPattern
import de.arturschwarz.unify.core.obj
import de.arturschwarz.unify.core.objects
import de.arturschwarz.unify.core.replacing
import de.arturschwarz.unify.core.runsText
import de.arturschwarz.unify.core.str
import de.arturschwarz.unify.core.walkJSON
import org.json.JSONArray
import org.json.JSONObject

/** One format of a video, as the player endpoint describes it. */
data class YouTubeFormat(
    val itag: Int,
    val url: String?,
    val signatureCipher: String?,
    val mimeType: String,
    val bitrate: Int,
    val contentLength: Long,
    /** The picture's height; 0 for audio. */
    val height: Int = 0,
)

/** The Google account signed in to YouTube Music, as its account menu shows it. */
@kotlinx.serialization.Serializable
data class YouTubeAccountInfo(val name: String, val handle: String = "", val photoURL: String? = null)

/** A playlist songs can be saved to, as YouTube Music's "Save to playlist" dialog lists it. */
data class YouTubePlaylistOption(val playlistID: String, val title: String, val containsAll: Boolean)

/** A titled row of YouTube Music's Home or New releases page. */
data class HomeShelf(val title: String, val items: List<Music>) {
    val id: String get() = title.lowercase()
}

/** An artist's page on YouTube Music: their albums, singles and EPs, and the artists it relates. */
data class ArtistPage(val releases: List<Music> = emptyList(), val related: List<Music> = emptyList())

/** Parsers for InnerTube answers (music.youtube.com's WEB_REMIX client and the player endpoint). */
object YouTubeParsing {
    private const val DURATION_PATTERN = "\\d{1,2}(:\\d{2}){1,2}"
    private val typeLabels = setOf("Song", "Video", "Episode")
    private const val ALBUM_PAGE = "MUSIC_PAGE_TYPE_ALBUM"
    /** "233M plays", "15M views": a row's audience, never its artist. */
    private const val COUNT_PATTERN = "[\\d.,]+[KMB]? (?:plays|views)"

    /** Every track row of a search, browse or continuation answer. */
    fun trackRows(response: Any?): List<Music> {
        val rows = mutableListOf<Music>()
        walkJSON(response) { node -> node.obj("musicResponsiveListItemRenderer")?.let(::trackRow)?.let(rows::add) }
        return rows
    }

    /** Every playlist among a search answer's rows. */
    fun playlistRows(response: Any?): List<Music> {
        val rows = mutableListOf<Music>()
        walkJSON(response) { node ->
            val renderer = node.obj("musicResponsiveListItemRenderer") ?: return@walkJSON
            val browseID = renderer.obj("navigationEndpoint")?.obj("browseEndpoint")?.str("browseId") ?: return@walkJSON
            if (!browseID.startsWith("VL") || browseID.startsWith("VLSE")) return@walkJSON
            val columns = renderer.objects("flexColumns").map { column -> runs(column).mapNotNull { it.opt("text") as? String }.joinToString("").trim() }
            val title = columns.firstOrNull()?.ifEmpty { null } ?: return@walkJSON
            val image = renderer.obj("thumbnail")?.obj("musicThumbnailRenderer")?.obj("thumbnail")?.objects("thumbnails")?.lastOrNull()?.str("url")
            rows.add(Music(id = YouTubeIDs.PLAYLIST + browseID.drop(2), title = title, subtitle = columns.getOrNull(1) ?: "",
                kind = MusicKind.playlist, imageURL = image?.let { largestImage(it, "") }))
        }
        return rows.distinctBy { it.id }
    }

    private fun runs(column: JSONObject?): List<JSONObject> =
        column?.obj("musicResponsiveListItemFlexColumnRenderer")?.obj("text")?.objects("runs") ?: emptyList()

    fun trackRow(renderer: JSONObject): Music? {
        val flex = renderer.objects("flexColumns")
        val titleRun = runs(flex.firstOrNull()).firstOrNull() ?: return null
        val title = titleRun.str("text") ?: return null
        val videoID = titleRun.obj("navigationEndpoint")?.obj("watchEndpoint")?.str("videoId")
            ?: renderer.obj("playlistItemData")?.str("videoId") ?: return null
        // Groups of runs separated by bullets: [type label], artists, album or views, duration.
        val groups = mutableListOf<List<JSONObject>>()
        for (column in flex.drop(1)) {
            var current = mutableListOf<JSONObject>()
            for (run in runs(column)) {
                if (run.opt("text") == " • ") {
                    if (current.isNotEmpty()) groups.add(current)
                    current = mutableListOf()
                } else {
                    current.add(run)
                }
            }
            if (current.isNotEmpty()) groups.add(current)
        }
        val texts = groups.map { group -> group.mapNotNull { it.opt("text") as? String }.joinToString("").trim() }
        val fixed = renderer.objects("fixedColumns").firstOrNull()?.obj("musicResponsiveListItemFixedColumnRenderer")
            ?.obj("text")?.objects("runs")?.firstOrNull()?.str("text")
        val duration = texts.lastOrNull { it.matchesPattern(DURATION_PATTERN) } ?: fixed?.takeIf { it.matchesPattern(DURATION_PATTERN) }
        val albumIndex = groups.indexOfFirst { group -> group.any { pageType(it) == ALBUM_PAGE } }.takeIf { it >= 0 }
        val rest = texts.withIndex().filter { (index, text) ->
            text.isNotEmpty() && !text.matchesPattern(DURATION_PATTERN) && index != albumIndex &&
                !(index == 0 && text in typeLabels) && !text.matchesPattern(COUNT_PATTERN)
        }
        val thumbnails = renderer.obj("thumbnail")?.obj("musicThumbnailRenderer")?.obj("thumbnail")?.objects("thumbnails")
        return Music(
            id = YouTubeIDs.TRACK + videoID, title = title, subtitle = rest.firstOrNull()?.value ?: "", kind = MusicKind.track,
            imageURL = largestImage(thumbnails?.lastOrNull()?.str("url"), videoID),
            durationMs = duration?.let(::durationMs) ?: 0, album = albumIndex?.let { texts[it] } ?: "",
        )
    }

    private fun pageType(run: JSONObject): String? =
        run.obj("navigationEndpoint")?.obj("browseEndpoint")?.obj("browseEndpointContextSupportedConfigs")
            ?.obj("browseEndpointContextMusicConfig")?.str("pageType")

    fun durationMs(text: String): Int = text.split(":").fold(0) { total, part -> total * 60 + (part.toIntOrNull() ?: 0) } * 1000

    /** Album art is served at any size: ask for a large square. Video stills fall back to their HD frame. */
    fun largestImage(url: String?, videoID: String): String? {
        if (url == null) return if (videoID.isEmpty()) null else "https://i.ytimg.com/vi/$videoID/hqdefault.jpg"
        if (url.contains("googleusercontent.com") || url.contains("ggpht.com")) return url.replacing("=w\\d+-h\\d+.*$", "=w544-h544-l90-rj")
        return url
    }

    /** The next page token; [preferShelf] reads it from the track shelf rather than from suggestions. */
    fun continuation(response: JSONObject, preferShelf: Boolean): String? {
        val root: Any = if (preferShelf) firstInJSON(response) { it.obj("musicPlaylistShelfRenderer") } ?: response else response
        return firstInJSON(root) { it.obj("continuationCommand")?.str("token") }
            ?: firstInJSON(root) { it.obj("nextContinuationData")?.str("continuation") }
    }

    /** Audio-only formats the player decodes as YouTube serves them to the Swift app: AAC in MP4. */
    fun audioFormats(response: JSONObject): List<YouTubeFormat> {
        val data = response.obj("streamingData") ?: return emptyList()
        return (data.objects("adaptiveFormats") + data.objects("formats")).mapNotNull { format ->
            val mime = format.str("mimeType")?.takeIf { it.startsWith("audio/mp4") } ?: return@mapNotNull null
            YouTubeFormat(format.int("itag") ?: 0, format.str("url"), format.str("signatureCipher") ?: format.str("cipher"),
                mime, format.int("bitrate") ?: 0, format.long("contentLength") ?: -1)
        }
    }

    /** Picture-only formats: H.264 in MP4. VP9 and AV1 copies are left out. */
    fun videoFormats(response: JSONObject): List<YouTubeFormat> {
        val data = response.obj("streamingData") ?: return emptyList()
        return data.objects("adaptiveFormats").mapNotNull { format ->
            val mime = format.str("mimeType")?.takeIf { it.startsWith("video/mp4") && it.contains("avc1") } ?: return@mapNotNull null
            val height = format.int("height")?.takeIf { it > 0 } ?: return@mapNotNull null
            YouTubeFormat(format.int("itag") ?: 0, format.str("url"), format.str("signatureCipher") ?: format.str("cipher"),
                mime, format.int("bitrate") ?: 0, format.long("contentLength") ?: -1, height)
        }
    }

    /** The tallest picture at or under [maxHeight] first; past that, the smallest one over it. */
    fun preferredVideo(formats: List<YouTubeFormat>, maxHeight: Int): List<YouTubeFormat> {
        val fitting = formats.filter { it.height <= maxHeight }.sortedWith(compareByDescending<YouTubeFormat> { it.height }.thenByDescending { it.bitrate })
        val larger = formats.filter { it.height > maxHeight }.sortedWith(compareBy<YouTubeFormat> { it.height }.thenByDescending { it.bitrate })
        return fitting + larger
    }

    /** Highest bitrate first; formats with a known length first, since the player can then seek in them. */
    fun preferredOrder(formats: List<YouTubeFormat>): List<YouTubeFormat> =
        formats.sortedWith(compareByDescending<YouTubeFormat> { it.contentLength > 0 }.thenByDescending { it.bitrate })

    private fun matchingKey(text: String): String =
        text.lowercase().replacing("[(\\[][^)\\]]*[)\\]]", " ").replacing("[^\\p{L}\\p{N}]+", " ").trim()

    /**
     * Official uploads that exist only as videos are kept when their channel is an artist the songs
     * shelf already shows; covers and lyric videos come from channels it does not show.
     */
    fun mergeVideoUploads(songs: List<Music>, videos: List<Music>): List<Music> {
        if (videos.isEmpty()) return songs
        val artists = songs.map { matchingKey(it.subtitle) }.toSet()
        val ids = songs.map { it.id }.toSet()
        val keys = songs.map { "${matchingKey(it.title)}|${matchingKey(it.subtitle)}" }.toMutableSet()
        val kept = HashMap<Int, Music>()
        videos.forEachIndexed { rank, video ->
            val known = songs.isEmpty() || matchingKey(video.subtitle) in artists
            if (known && video.id !in ids && keys.add("${matchingKey(video.title)}|${matchingKey(video.subtitle)}")) kept[rank] = video
        }
        if (kept.isEmpty()) return songs
        val merged = mutableListOf<Music>()
        for (rank in 0 until maxOf(songs.size, videos.size)) {
            if (rank < songs.size) merged.add(songs[rank])
            kept[rank]?.let(merged::add)
        }
        return merged
    }

    // Signed-in pages

    fun accountMenu(response: JSONObject): YouTubeAccountInfo? {
        val header = firstInJSON(response) { it.obj("activeAccountHeaderRenderer") } ?: return null
        val name = runsText(header.obj("accountName")) ?: return null
        val handle = runsText(header.obj("channelHandle")) ?: runsText(header.obj("email")) ?: ""
        val photo = header.obj("accountPhoto")?.objects("thumbnails")?.lastOrNull()?.str("url")
        return YouTubeAccountInfo(name, handle, photo)
    }

    /** The playlists of a "Save to playlist" answer. Liked Music and Watch Later are left out. */
    fun addToPlaylistOptions(response: JSONObject): List<YouTubePlaylistOption> {
        val options = mutableListOf<YouTubePlaylistOption>()
        val seen = HashSet<String>()
        walkJSON(response) { node ->
            val option = node.obj("playlistAddToOptionRenderer") ?: return@walkJSON
            val id = option.str("playlistId") ?: return@walkJSON
            if (id in setOf("LM", "WL") || !seen.add(id)) return@walkJSON
            options.add(YouTubePlaylistOption(id, runsText(option.obj("title")) ?: "Playlist", option.str("containsSelectedVideos") == "ALL"))
        }
        return options
    }

    /** What `browse/edit_playlist` takes to add [videoIDs] to [playlistID]: one `ACTION_ADD_VIDEO` for each, in order. */
    fun addToPlaylistBody(videoIDs: List<String>, playlistID: String): JSONObject {
        var bare = playlistID.removePrefix(YouTubeIDs.PLAYLIST)
        bare = bare.removePrefix("VL")
        val actions = JSONArray()
        for (id in videoIDs) actions.put(JSONObject().put("action", "ACTION_ADD_VIDEO").put("addedVideoId", id))
        return JSONObject().put("playlistId", bare).put("actions", actions)
    }

    /** Playlist cards of the library grid. The "New playlist" card and podcast lists are left out. */
    fun libraryPlaylists(response: JSONObject): List<Music> {
        val playlists = mutableListOf<Music>()
        walkJSON(response) { node ->
            val card = node.obj("musicTwoRowItemRenderer") ?: return@walkJSON
            val titleRun = card.obj("title")?.objects("runs")?.firstOrNull() ?: return@walkJSON
            val browseID = (titleRun.obj("navigationEndpoint") ?: card.obj("navigationEndpoint"))?.obj("browseEndpoint")?.str("browseId") ?: ""
            val title = titleRun.str("text")
            if (!browseID.startsWith("VL") || browseID.startsWith("VLSE") || title == null) return@walkJSON
            val subtitleRuns = card.obj("subtitle")?.objects("runs") ?: emptyList()
            val owner = if (subtitleRuns.size >= 3) subtitleRuns.firstOrNull()?.str("text") else null
            val image = card.obj("thumbnailRenderer")?.obj("musicThumbnailRenderer")?.obj("thumbnail")?.objects("thumbnails")?.lastOrNull()?.str("url")
            playlists.add(Music(id = YouTubeIDs.PLAYLIST + browseID.drop(2), title = title, subtitle = runsText(card.obj("subtitle")) ?: "",
                kind = MusicKind.playlist, imageURL = image?.let { largestImage(it, "") }, owner = owner))
        }
        return playlists
    }

    // Home, New releases and artist pages

    /** The page's rows of songs, albums, playlists and artists, in order. Podcasts and empty rows are left out. */
    fun shelves(response: JSONObject): List<HomeShelf> {
        val sections = firstInJSON(response) { it.obj("sectionListRenderer") ?: it.obj("sectionListContinuation") }
        val shelves = (sections?.objects("contents") ?: emptyList()).mapNotNull { section ->
            section.obj("musicCarouselShelfRenderer")?.let { carousel ->
                val header = carousel.obj("header")?.obj("musicCarouselShelfBasicHeaderRenderer")
                return@mapNotNull shelf(runsText(header?.obj("title")), carousel.objects("contents"))
            }
            section.obj("musicShelfRenderer")?.let { plain -> return@mapNotNull shelf(runsText(plain.obj("title")), plain.objects("contents")) }
            null
        }
        return merged(shelves)
    }

    /** Shelves of the same title (a later page repeats some) become one, in the first one's place. */
    fun merged(shelves: List<HomeShelf>): List<HomeShelf> {
        val byID = LinkedHashMap<String, HomeShelf>()
        for (shelf in shelves) {
            val known = byID[shelf.id]
            byID[shelf.id] = if (known == null) shelf else known.copy(items = known.items + shelf.items)
        }
        return byID.values.map { it.copy(items = it.items.distinctBy { item -> item.id }) }
    }

    /** The token of the Home page's next rows. */
    fun sectionContinuation(response: JSONObject): String? = firstInJSON(response) { it.obj("nextContinuationData")?.str("continuation") }

    private fun shelf(title: String?, rows: List<JSONObject>): HomeShelf? {
        title ?: return null
        val items = rows.mapNotNull { row ->
            row.obj("musicTwoRowItemRenderer")?.let { return@mapNotNull card(it) }
            row.obj("musicResponsiveListItemRenderer")?.let { if (!isPodcast(it)) return@mapNotNull trackRow(it) }
            null
        }
        return if (items.isEmpty()) null else HomeShelf(title, items)
    }

    /** A two-row card: a song or video (it carries a watch endpoint), or a page to open. */
    private fun card(renderer: JSONObject): Music? {
        if (isPodcast(renderer)) return null
        val titleRun = renderer.obj("title")?.objects("runs")?.firstOrNull() ?: return null
        val title = titleRun.str("text") ?: return null
        val endpoint = renderer.obj("navigationEndpoint") ?: titleRun.obj("navigationEndpoint")
        val subtitle = runsText(renderer.obj("subtitle")) ?: ""
        val thumbnail = renderer.obj("thumbnailRenderer")?.obj("musicThumbnailRenderer")?.obj("thumbnail")?.objects("thumbnails")?.lastOrNull()?.str("url")
        endpoint?.obj("watchEndpoint")?.str("videoId")?.let { videoID ->
            // "Artist • 4.1M views": only the artist names the song.
            val artist = subtitle.split(" • ").firstOrNull { it != "Song" && it != "Video" } ?: ""
            return Music(id = YouTubeIDs.TRACK + videoID, title = title, subtitle = artist, kind = MusicKind.track,
                imageURL = largestImage(thumbnail, videoID))
        }
        val browse = endpoint?.obj("browseEndpoint") ?: return null
        val browseID = browse.str("browseId") ?: return null
        val page = browse.obj("browseEndpointContextSupportedConfigs")?.obj("browseEndpointContextMusicConfig")?.str("pageType")
        val image = thumbnail?.let { largestImage(it, "") }
        if (page == "MUSIC_PAGE_TYPE_ALBUM") {
            // An album plays as the playlist its play button names.
            val playlist = firstInJSON(renderer.obj("thumbnailOverlay")) {
                it.obj("watchPlaylistEndpoint")?.str("playlistId") ?: it.obj("watchEndpoint")?.str("playlistId")
            } ?: return null
            return Music(id = YouTubeIDs.PLAYLIST + playlist, title = title, subtitle = subtitle, kind = MusicKind.album, imageURL = image)
        }
        if (page == "MUSIC_PAGE_TYPE_ARTIST") {
            return Music(id = YouTubeIDs.ARTIST + browseID, title = title, subtitle = "Artist", kind = MusicKind.artist, imageURL = image)
        }
        if (!browseID.startsWith("VL") || browseID.startsWith("VLSE")) return null
        return Music(id = YouTubeIDs.PLAYLIST + browseID.drop(2), title = title, subtitle = subtitle, kind = MusicKind.playlist, imageURL = image)
    }

    private fun isPodcast(renderer: JSONObject): Boolean = firstInJSON(renderer) { node ->
        val kind = node.obj("watchEndpointMusicConfig")?.str("musicVideoType")
            ?: node.obj("browseEndpointContextMusicConfig")?.str("pageType") ?: ""
        if (kind.contains("PODCAST") || kind.contains("EPISODE") || kind.contains("NON_MUSIC")) true else null
    } == true

    /**
     * Whether [videoID] has a picture of its own, from its row in a YouTube Music `next` answer; null
     * when the answer has no such row. A "song" (`MUSIC_VIDEO_TYPE_ATV`) is an art track.
     */
    fun hasMusicVideo(response: JSONObject, videoID: String): Boolean? {
        val row = firstInJSON(response) { node -> node.obj("playlistPanelVideoRenderer")?.takeIf { it.str("videoId") == videoID } } ?: return null
        val type = firstInJSON(row) { it.obj("watchEndpointMusicConfig")?.str("musicVideoType") }
        return type != "MUSIC_VIDEO_TYPE_ATV"
    }

    data class ArtistLink(val name: String, val browseID: String)

    /** Every artist a response credits with a link to their page, each once, in order. */
    fun artistLinks(response: Any?): List<ArtistLink> {
        val links = mutableListOf<ArtistLink>()
        val seen = HashSet<String>()
        walkJSON(response) { node ->
            val name = node.str("text") ?: return@walkJSON
            val browse = node.obj("navigationEndpoint")?.obj("browseEndpoint") ?: return@walkJSON
            val id = browse.str("browseId") ?: return@walkJSON
            if (browse.obj("browseEndpointContextSupportedConfigs")?.obj("browseEndpointContextMusicConfig")?.str("pageType") != "MUSIC_PAGE_TYPE_ARTIST") return@walkJSON
            if (seen.add(id)) links.add(ArtistLink(name, id))
        }
        return links
    }

    /** The releases and related artists of an artist's page. Releases name [artist]. */
    fun artistPage(response: JSONObject, artist: String): ArtistPage {
        val releases = mutableListOf<Music>()
        val related = mutableListOf<Music>()
        val seen = HashSet<String>()
        for (shelf in shelves(response)) {
            val title = shelf.title.lowercase()
            if (title.contains("featured") || title.contains("appears")) continue
            for (item in shelf.items) {
                if (!seen.add(item.id)) continue
                when (item.kind) {
                    MusicKind.album -> releases.add(item.copy(subtitle = listOf(artist, item.subtitle).filter { it.isNotEmpty() }.joinToString(" • ")))
                    MusicKind.artist -> related.add(item)
                    else -> {}
                }
            }
        }
        return ArtistPage(releases, related)
    }

    /** The year a release line names ("Single • 2025"), if any. */
    fun releaseYear(subtitle: String): Int? = subtitle.split(" • ").reversed().firstNotNullOfOrNull { part ->
        val text = part.trim()
        if (text.length == 4) text.toIntOrNull()?.takeIf { it in 1900..2100 } else null
    }
}
