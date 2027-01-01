package de.arturschwarz.unify.app

import android.net.Uri
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import de.arturschwarz.unify.core.AppFiles
import de.arturschwarz.unify.core.DEVICE_NAME
import de.arturschwarz.unify.core.ListeningHistory
import de.arturschwarz.unify.core.LocalFileIDs
import de.arturschwarz.unify.core.LocalIDs
import de.arturschwarz.unify.core.LocalPlaylist
import de.arturschwarz.unify.core.LocalPlaylists
import de.arturschwarz.unify.core.Music
import de.arturschwarz.unify.core.MusicKind
import de.arturschwarz.unify.core.MusicSource
import de.arturschwarz.unify.core.PlaylistCsv
import de.arturschwarz.unify.core.Prefs
import de.arturschwarz.unify.core.Preferences
import de.arturschwarz.unify.core.SidebarSection
import de.arturschwarz.unify.core.SoundCloudIDs
import de.arturschwarz.unify.core.SpotifyCollectionIDs
import de.arturschwarz.unify.core.TrackList
import de.arturschwarz.unify.core.TrackOrder
import de.arturschwarz.unify.core.TrackSearch
import de.arturschwarz.unify.core.YouTubeIDs
import de.arturschwarz.unify.core.formatSongCount
import de.arturschwarz.unify.core.playlistCover
import de.arturschwarz.unify.library.LocalFiles
import de.arturschwarz.unify.playback.Downloads
import de.arturschwarz.unify.playback.Player
import de.arturschwarz.unify.soundcloud.SoundCloud
import de.arturschwarz.unify.soundcloud.SoundCloudAccountInfo
import de.arturschwarz.unify.soundcloud.SoundCloudFailure
import de.arturschwarz.unify.spotify.SpotifyCatalog
import de.arturschwarz.unify.spotify.SpotifyFailure
import de.arturschwarz.unify.spotify.SpotifyGoogle
import de.arturschwarz.unify.spotify.SpotifyProfile
import de.arturschwarz.unify.spotify.SpotifySession
import de.arturschwarz.unify.youtube.YouTubeAccount
import de.arturschwarz.unify.youtube.YouTubeAccountInfo
import de.arturschwarz.unify.youtube.YouTubeMusic
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Deferred
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.async
import kotlinx.coroutines.awaitAll
import kotlinx.coroutines.coroutineScope
import kotlinx.coroutines.launch
import kotlinx.serialization.Serializable
import kotlinx.serialization.builtins.ListSerializer
import kotlinx.serialization.builtins.MapSerializer
import kotlinx.serialization.builtins.serializer
import java.util.UUID

/** An artist whose page is opened: by name, with what tells their Spotify artist apart from others of that name. */
data class ArtistRef(val name: String, val spotifyID: String? = null, val track: String? = null)

/** Songs on their way to a playlist, while the playlist is chosen. */
data class PlaylistAddition(val tracks: List<Music>, val id: String = UUID.randomUUID().toString())

/** A page of the app. A playlist's page is the same page when its name or song count changes. */
sealed class Page {
    abstract val identity: String

    data object Home : Page() { override val identity = "home" }
    data object Search : Page() { override val identity = "search" }
    data object Settings : Page() { override val identity = "settings" }
    data object Accounts : Page() { override val identity = "accounts" }
    data object Equalizer : Page() { override val identity = "equalizer" }
    data object SpotifyLiked : Page() { override val identity = "liked.spotify" }
    data object SoundCloudLikes : Page() { override val identity = "liked.soundcloud" }

    /** A folder of Local Audio Files: one added from this phone, or Added Files. */
    class LocalFolder(val id: String) : Page() {
        override val identity get() = "folder.$id"
    }

    class Playlist(val playlist: Music) : Page() {
        override val identity get() = "playlist.${playlist.id}"
    }

    /** An artist's page: from Spotify where it knows them, and the songs heard by them. */
    class Artist(val artist: ArtistRef) : Page() {
        override val identity get() = "artist.${artist.name.lowercase()}"
    }

    override fun equals(other: Any?): Boolean = other is Page && other.identity == identity
    override fun hashCode(): Int = identity.hashCode()

    val isCollection: Boolean get() = this is SpotifyLiked || this is SoundCloudLikes || this is LocalFolder || this is Playlist || this is Artist
}

/** Something to tell the user once. */
data class Notice(val title: String, val message: String)

/** A short line shown for a moment at the bottom of the screen, which asks for nothing. Each one is new, even with the same words. */
data class Snack(val message: String, val id: Long = System.nanoTime())

@Serializable
private data class LibrarySnapshot(val spotify: List<Music> = emptyList(), val youtubeMusic: List<Music> = emptyList(), val soundCloud: List<Music> = emptyList())

/** The accounts, the libraries they open and what each page shows. */
object AppModel {
    sealed class SpotifySignIn {
        data object Idle : SpotifySignIn()
        data object Working : SpotifySignIn()
        data class AwaitingCode(val length: Int) : SpotifySignIn()
        data class Failed(val message: String) : SpotifySignIn()
    }

    val scope = CoroutineScope(SupervisorJob() + Dispatchers.Main.immediate)

    /** The page shown, opened through [open]. */
    var selection: Page by mutableStateOf(Page.Home)
        private set
    /** Counts the pages opened, so the navigation follows each one, also a page opened twice. */
    var openings by mutableIntStateOf(0)
        private set
    /** Whether the large player covers the screen. */
    var nowPlayingShown by mutableStateOf(false)
        private set

    fun setNowPlaying(shown: Boolean) {
        nowPlayingShown = shown
    }

    /** Shows [item], leaving the large player if it is open. */
    fun open(item: Page) {
        if (nowPlayingShown) setNowPlaying(false)
        selection = item
        openings++
    }

    /** The text of the search field, kept while other pages are shown. */
    var searchQuery by mutableStateOf("")
    var searchSubmissions by mutableIntStateOf(0)
    /** The search page's scope and results, kept while other pages are shown. */
    val musicSearch = MusicSearch()
    var spotifyUser: String? by mutableStateOf(null)
        private set
    var spotifyProfile: SpotifyProfile? by mutableStateOf(null)
        private set
    var youtubeAccount: YouTubeAccountInfo? by mutableStateOf(null)
        private set
    var soundCloudAccount: SoundCloudAccountInfo? by mutableStateOf(null)
        private set

    /** The accounts' playlists, kept between launches: the library shows them at once, and without the network. */
    var spotifyPlaylists: List<Music> by mutableStateOf(emptyList())
        private set
    var youtubePlaylists: List<Music> by mutableStateOf(emptyList())
        private set
    var soundCloudPlaylists: List<Music> by mutableStateOf(emptyList())
        private set
    var libraryErrors: Map<MusicSource, String> by mutableStateOf(emptyMap())
        private set
    /** Covers built from the tracks of playlists that have no picture, by playlist id. */
    var playlistCovers: Map<String, List<String>> by mutableStateOf(emptyMap())
        private set
    var loadingLibraries by mutableStateOf(false)
        private set

    var spotifySignIn: SpotifySignIn by mutableStateOf(SpotifySignIn.Idle)
    private var codeRequest: CompletableDeferred<String>? = null
    private val trackCache = HashMap<String, TrackList>()
    /** Moves on when a list read before is changed here, so the pages that show it read it again. */
    var trackCacheEdits by mutableIntStateOf(0)
        private set
    private val trackLoads = HashMap<String, Deferred<TrackList>>()

    lateinit var history: ListeningHistory
        private set
    lateinit var local: LocalPlaylists
        private set
    val home = HomeFeed()
    var sortOrders: Map<String, String> by mutableStateOf(emptyMap())
        private set
    var sidebarSections: List<SidebarSection> by mutableStateOf(SidebarSection.entries.toList())
        private set
    /** The collection a tap is reading before it plays. */
    var startingPlayback: Page? by mutableStateOf(null)
        private set
    private var playRequest = 0

    var creatingPlaylist by mutableStateOf(false)
    var addingToPlaylist: PlaylistAddition? by mutableStateOf(null)
    var playlistToRemove: Music? by mutableStateOf(null)
    var playlistToRename: Music? by mutableStateOf(null)
    var localFilesToRemove: List<Music>? by mutableStateOf(null)
    var localFolderToRemove: Music? by mutableStateOf(null)
    var notice: Notice? by mutableStateOf(null)
    /** The snackbar to show next. */
    var snack: Snack? by mutableStateOf(null)
    /** Asks the screen to open the file chooser for CSV playlists. */
    var importingPlaylist by mutableStateOf(false)
    /** Whether the introduction covers the screen: at the first launch only. */
    var onboarding by mutableStateOf(false)
        private set

    private var loaded = false
    private var started = false

    /** Reads what is kept on this phone. Runs once, on the main thread. */
    fun load() {
        if (loaded) return
        loaded = true
        history = ListeningHistory(AppFiles.file("listening-history.json"))
        local = LocalPlaylists(AppFiles.file("playlists.json"))
        LocalFiles.load()
        Downloads.load()
        AppFiles.read(LibrarySnapshot.serializer(), AppFiles.file("library.json"))?.let {
            spotifyPlaylists = it.spotify
            youtubePlaylists = it.youtubeMusic
            soundCloudPlaylists = it.soundCloud
        }
        spotifyProfile = Prefs.value(SpotifyProfile.serializer(), "spotify.profile")
        playlistCovers = Prefs.value(MapSerializer(String.serializer(), ListSerializer(String.serializer())), "library.playlistCovers") ?: emptyMap()
        sortOrders = Prefs.value(MapSerializer(String.serializer(), String.serializer()), Preferences.SORT_ORDERS) ?: emptyMap()
        sidebarSections = SidebarSection.arranged(Prefs.string(Preferences.SIDEBAR_SECTIONS)?.split(",") ?: emptyList())
        home.taste = { tasteArtists() }
        // Someone who used Unify before has playlists, plays or files: they skip the introduction.
        if (!Prefs.bool(Preferences.ONBOARDING_DONE)) {
            if (history.plays.isEmpty() && local.all.isEmpty() && LocalFiles.all.isEmpty()) onboarding = true
            else Prefs.setBool(Preferences.ONBOARDING_DONE, true)
        }
        // A downloaded local playlist follows its playlist: new songs are fetched, removed ones let go.
        local.onSave = { playlists ->
            for (collection in Downloads.collections.filter { it.id.startsWith(LocalIDs.PLAYLIST) }) {
                val playlist = playlists.firstOrNull { it.id == collection.id }
                if (playlist != null) Downloads.update(playlist.music, playlist.tracks) else Downloads.remove(collection.id)
            }
        }
    }

    private fun saveLibrary() {
        AppFiles.write(LibrarySnapshot.serializer(), LibrarySnapshot(spotifyPlaylists, youtubePlaylists, soundCloudPlaylists), AppFiles.file("library.json"))
    }

    fun start() {
        load()
        if (started) return
        started = true
        Player.onListened = { track, context -> history.record(track, context) }
        // As on the Mac: each song that starts looks for a new release (GitHub answers an unchanged one without counting it).
        Player.onTrackStarted = { Updater.checkSoon() }
        Player.listedOrder = { context ->
            val page = page(context)
            cachedList(page)?.ordered(order(page))
        }
        scope.launch {
            // Files put in the added folders since the last launch appear, deleted ones drop out.
            launch { for (folder in LocalFiles.folders) rescanLocalFolder(folder.id) }
            spotifyUser = runCatching { kotlinx.coroutines.withContext(Dispatchers.IO) { SpotifySession.username } }.getOrNull()
            youtubeAccount = kotlinx.coroutines.withContext(Dispatchers.IO) { YouTubeAccount.accountInfo }
            soundCloudAccount = kotlinx.coroutines.withContext(Dispatchers.IO) { SoundCloud.account }
            if (onboarding && hasAccount) finishOnboarding()
            if (!onboarding && Prefs.bool(Preferences.RESUME_AT_LAUNCH)) Player.playRestored()
            launch { home.refresh() }
            refreshLibraries()
        }
    }

    val hasAccount: Boolean get() = spotifyUser != null || youtubeAccount != null || soundCloudAccount != null

    fun finishOnboarding() {
        onboarding = false
        Prefs.setBool(Preferences.ONBOARDING_DONE, true)
    }

    fun showOnboarding() {
        setNowPlaying(false)
        onboarding = true
    }

    suspend fun refreshLibraries() {
        loadingLibraries = true
        try {
            coroutineScope {
                listOf(async { refreshSpotify() }, async { refreshYouTube() }, async { refreshSoundCloud() }).awaitAll()
            }
        } finally {
            loadingLibraries = false
        }
        scope.launch { refreshDownloadedLists() }
        scope.launch { refreshLikes() }
    }

    // Likes

    /** The songs liked on their own service, by id, for the services in [likesKnown]. */
    var likedIDs: Set<String> by mutableStateOf(emptySet())
        private set
    /** The services whose likes have been read: only their songs show a heart. */
    var likesKnown: Set<MusicSource> by mutableStateOf(emptySet())
        private set
    private val likesSending = HashSet<String>()

    /** Whether [music] can be liked here: a song of a service signed in, whose likes are known. */
    fun canLike(music: Music): Boolean {
        if (music.kind != MusicKind.track || music.source !in likesKnown) return false
        return when (music.source) {
            MusicSource.spotify -> spotifyUser != null && music.id.startsWith("spotify:track:")
            MusicSource.youtubeMusic -> youtubeAccount != null && music.id.startsWith(YouTubeIDs.TRACK)
            MusicSource.soundCloud -> soundCloudAccount != null && music.id.startsWith(SoundCloudIDs.TRACK)
            else -> false
        }
    }

    fun isLiked(music: Music): Boolean = music.id in likedIDs

    /** The name of the list a song's like puts it in. */
    fun likesListName(source: MusicSource): String = when (source) {
        MusicSource.spotify -> "Liked Songs"
        MusicSource.youtubeMusic -> "Liked Music"
        MusicSource.soundCloud -> "Likes"
        else -> ""
    }

    /** Reads the likes of every service signed in, together. A service that cannot be read keeps what was known. */
    suspend fun refreshLikes() {
        val hasSpotify = spotifyUser != null
        val hasYouTube = youtubeAccount != null
        val hasSoundCloud = soundCloudAccount != null
        val (spotify, youtube, soundCloud) = coroutineScope {
            val a = async { if (hasSpotify) runCatching { SpotifyCatalog.likedTrackURIs() }.getOrNull() else null }
            val b = async { if (hasYouTube) runCatching { YouTubeAccount.likedVideoIDs() }.getOrNull()?.map { YouTubeIDs.TRACK + it }?.toSet() else null }
            val c = async { if (hasSoundCloud) runCatching { SoundCloud.likedTrackIDs() }.getOrNull()?.map { SoundCloudIDs.TRACK + it }?.toSet() else null }
            Triple(a.await(), b.await(), c.await())
        }
        for ((source, signedIn, ids) in listOf(Triple(MusicSource.spotify, hasSpotify, spotify),
            Triple(MusicSource.youtubeMusic, hasYouTube, youtube), Triple(MusicSource.soundCloud, hasSoundCloud, soundCloud))) {
            if (!signedIn) {
                likesKnown = likesKnown - source
                likedIDs = likedIDs.filter { sourceOf(it) != source }.toSet()
            } else if (ids != null) {
                likedIDs = likedIDs.filter { sourceOf(it) != source }.toSet() + ids
                likesKnown = likesKnown + source
            }
        }
    }

    private fun sourceOf(id: String) = Music(id = id, title = "", subtitle = "", kind = MusicKind.track).source

    /** Likes [music] on its service, or takes the like back. The heart changes at once; if the service refuses, it changes back. */
    fun toggleLike(music: Music) {
        if (!canLike(music) || !likesSending.add(music.id)) return
        val liked = !isLiked(music)
        keepLike(music, liked)
        scope.launch {
            try {
                when (music.source) {
                    MusicSource.spotify -> SpotifyCatalog.setLiked(music.id, liked)
                    MusicSource.youtubeMusic -> YouTubeAccount.setLiked(music.id.removePrefix(YouTubeIDs.TRACK), liked)
                    MusicSource.soundCloud -> music.id.removePrefix(SoundCloudIDs.TRACK).toLongOrNull()?.let { SoundCloud.setLiked(it, liked) }
                    else -> {}
                }
            } catch (cancelled: CancellationException) {
                throw cancelled
            } catch (error: Exception) {
                keepLike(music, !liked)
                notice = Notice(if (liked) "Couldn’t Like the Song" else "Couldn’t Remove the Like", error.message ?: "")
            } finally {
                likesSending.remove(music.id)
            }
        }
    }

    /** Marks [music] liked or not here, and puts it at the top of its service's list of likes, or takes it out, if that list was read. */
    private fun keepLike(music: Music, liked: Boolean) {
        likedIDs = if (liked) likedIDs + music.id else likedIDs - music.id
        val list = when (music.source) {
            MusicSource.spotify -> context(Page.SpotifyLiked)
            MusicSource.soundCloud -> context(Page.SoundCloudLikes)
            MusicSource.youtubeMusic -> youtubePlaylists.firstOrNull { it.id == YouTubeIDs.PLAYLIST + "LM" }
            else -> null
        }
        val key = if (music.source == MusicSource.youtubeMusic) YouTubeIDs.PLAYLIST + "LM" else list?.id ?: return
        val known = trackCache[key] ?: return
        val dated = known.addedAt.size == known.tracks.size && known.addedAt.isNotEmpty()
        val updated = if (liked) {
            if (known.tracks.any { it.id == music.id }) return
            // Lists of likes keep the newest first.
            known.copy(tracks = listOf(music) + known.tracks, addedAt = if (dated) listOf(System.currentTimeMillis()) + known.addedAt else known.addedAt)
        } else {
            val kept = known.tracks.indices.filter { known.tracks[it].id != music.id }
            known.copy(tracks = kept.map { known.tracks[it] }, addedAt = if (dated) kept.map { known.addedAt[it] } else known.addedAt)
        }
        trackCache[key] = updated
        list?.let { Downloads.update(it, updated.tracks) }
        trackCacheEdits++
    }

    /** Reads each downloaded list of a service again, so a song taken out of it there is deleted here, and one put in is fetched. */
    suspend fun refreshDownloadedLists() {
        for (collection in Downloads.collections) {
            val item = collection.item
            if (item.id.startsWith(LocalIDs.PREFIX) || item.id.startsWith(LocalFileIDs.PREFIX) || !canOpen(item)) continue
            runCatching { trackList(page(item), reload = true) }
        }
    }

    private suspend fun refreshSpotify() {
        if (spotifyUser == null) {
            spotifyPlaylists = emptyList()
            saveLibrary()
            return
        }
        try {
            spotifyPlaylists = SpotifyCatalog.playlists()
            saveLibrary()
            libraryErrors = libraryErrors - MusicSource.spotify
            scope.launch { refreshSpotifyProfile() }
            val playlists = spotifyPlaylists
            scope.launch { loadMissingCovers(playlists) }
        } catch (cancelled: CancellationException) {
            throw cancelled
        } catch (error: Exception) {
            libraryErrors = libraryErrors + (MusicSource.spotify to (error.message ?: ""))
            if ((error as? SpotifyFailure)?.kind == SpotifyFailure.Kind.authRequired) signOutSpotify()
        }
    }

    private suspend fun refreshYouTube() {
        if (youtubeAccount == null) {
            youtubePlaylists = emptyList()
            saveLibrary()
            return
        }
        try {
            youtubePlaylists = YouTubeAccount.libraryPlaylists()
            saveLibrary()
            libraryErrors = libraryErrors - MusicSource.youtubeMusic
        } catch (cancelled: CancellationException) {
            throw cancelled
        } catch (error: Exception) {
            libraryErrors = libraryErrors + (MusicSource.youtubeMusic to (error.message ?: ""))
        }
    }

    private suspend fun refreshSoundCloud() {
        if (soundCloudAccount == null) {
            soundCloudPlaylists = emptyList()
            saveLibrary()
            return
        }
        try {
            soundCloudPlaylists = SoundCloud.libraryPlaylists()
            saveLibrary()
            libraryErrors = libraryErrors - MusicSource.soundCloud
        } catch (cancelled: CancellationException) {
            throw cancelled
        } catch (error: Exception) {
            libraryErrors = libraryErrors + (MusicSource.soundCloud to (error.message ?: ""))
        }
        // A refresh token SoundCloud refused signs the account out.
        soundCloudAccount = SoundCloud.account
    }

    // Covers

    /** The picture of [playlist], or the cover built from its tracks; empty while neither is known. */
    fun cover(playlist: Music): List<String> {
        local.playlist(playlist.id)?.let { return playlistCover(it.tracks) }
        return playlist.imageURL?.let { listOf(it) } ?: playlistCovers[playlist.id] ?: emptyList()
    }

    /** Builds covers for the Spotify playlists without a picture from their first tracks, four playlists at a time. */
    private suspend fun loadMissingCovers(playlists: List<Music>) {
        val bare = playlists.filter { it.imageURL == null }.map { it.id }
        val found = HashMap<String, List<String>>()
        for (group in bare.chunked(4)) {
            coroutineScope {
                group.map { id -> async { id to runCatching { SpotifyCatalog.playlistOpening(id) }.getOrNull() } }.awaitAll()
                    .forEach { (id, tracks) -> if (tracks != null) found[id] = playlistCover(tracks) }
            }
        }
        if (found.isEmpty()) return
        playlistCovers = playlistCovers + found
        saveCovers()
    }

    private fun rememberCover(playlist: Music, tracks: List<Music>) {
        if (playlist.imageURL != null) return
        val cover = playlistCover(tracks)
        if (playlistCovers[playlist.id] == cover) return
        playlistCovers = playlistCovers + (playlist.id to cover)
        saveCovers()
    }

    private fun saveCovers() =
        Prefs.setValue(MapSerializer(String.serializer(), ListSerializer(String.serializer())), "library.playlistCovers", playlistCovers)

    // Pages

    /** The list of [item] if it needs no request: already read, or kept on this phone. */
    fun cachedList(item: Page): TrackList? {
        @Suppress("UNUSED_VARIABLE") val edits = trackCacheEdits
        return when (item) {
            is Page.Artist -> TrackList(history.tracks(item.artist.name))
            is Page.LocalFolder -> LocalFiles.files(item.id).let { files -> TrackList(files.map { it.music }, files.map { it.addedAt }) }
            is Page.Playlist -> if (item.playlist.source == MusicSource.local) TrackList(local.playlist(item.playlist.id)?.tracks ?: emptyList())
            else trackCache[item.playlist.id]
            else -> cacheKey(item)?.let { trackCache[it] }
        }
    }

    suspend fun trackList(item: Page, reload: Boolean = false): TrackList {
        if (!reload) cachedList(item)?.let { return it }
        val key = cacheKey(item) ?: return TrackList()
        if (!reload) trackLoads[key]?.let { return it.await() }
        val load = scope.async { fetchList(item) }
        trackLoads[key] = load
        val list = try {
            load.await()
        } catch (cancelled: CancellationException) {
            throw cancelled
        } catch (error: Exception) {
            if (trackLoads[key] === load) trackLoads.remove(key)
            // Without the network a downloaded list still opens, with its songs as last seen.
            Downloads.collections.firstOrNull { it.id == key }?.let { return TrackList(it.tracks) }
            throw error
        }
        // A sign-out meanwhile dropped the request: its answer is not kept.
        if (trackLoads[key] === load) {
            trackLoads.remove(key)
            trackCache[key] = list
            if (item is Page.Playlist) rememberCover(item.playlist, list.tracks)
            context(item)?.let { Downloads.update(it, list.tracks) }
            trackCacheEdits++
        }
        return list
    }

    /** The listener's artists, from what they played and from the songs in their playlists and likes known on this phone. */
    fun tasteArtists(): List<TasteArtist> {
        val library = local.all.flatMap { it.tracks } + Downloads.collections.flatMap { it.tracks } + trackCache.values.flatMap { it.tracks }
        return NewMusicPicks.taste(history.plays, library)
    }

    // Downloads

    /** Whether [item]'s songs can be kept on this phone: playlists and lists of likes. */
    fun canDownload(item: Page): Boolean = item is Page.SpotifyLiked || item is Page.SoundCloudLikes || item is Page.Playlist

    /** Keeps [item]'s songs on this phone, reading the list first when it is not known yet. */
    fun download(item: Page) {
        if (!canDownload(item)) return
        var context = context(item) ?: return
        scope.launch {
            try {
                val list = trackList(item)
                local.playlist(context.id)?.let { context = it.music }
                Downloads.keep(context, list.tracks)
                val title = title(item)
                snack = Snack(if (Downloads.isComplete(context.id)) "“$title” is downloaded" else "Downloading “$title”")
            } catch (cancelled: CancellationException) {
                throw cancelled
            } catch (error: Exception) {
                notice = Notice("Download Failed", error.message ?: "")
            }
        }
    }

    fun removeDownload(item: Page) {
        cacheKey(item)?.let(Downloads::remove)
    }

    private suspend fun fetchList(item: Page): TrackList = when (item) {
        Page.SpotifyLiked -> SpotifyCatalog.likedSongs()
        Page.SoundCloudLikes -> SoundCloud.likes()
        is Page.Playlist -> {
            val playlist = item.playlist
            when {
                playlist.id.startsWith("spotify:album:") -> SpotifyCatalog.albumTracks(playlist.id)
                playlist.id.startsWith("spotify:") -> SpotifyCatalog.playlistTracks(playlist.id)
                playlist.id.startsWith(YouTubeIDs.PLAYLIST) -> {
                    val id = playlist.id.removePrefix(YouTubeIDs.PLAYLIST)
                    val tracks = if (YouTubeAccount.signedIn) YouTubeAccount.playlist(id) else YouTubeMusic.playlist(id)
                    // Liked Music lists the latest like first; other playlists add at the end.
                    TrackList(tracks, newestFirst = id == "LM")
                }
                playlist.id.startsWith(SoundCloudIDs.PLAYLIST) ->
                    playlist.id.removePrefix(SoundCloudIDs.PLAYLIST).toLongOrNull()?.let { TrackList(SoundCloud.playlist(it)) } ?: TrackList()
                else -> TrackList()
            }
        }
        else -> TrackList()
    }

    /** The key a list is cached and downloaded under. */
    fun cacheKey(item: Page): String? = when (item) {
        Page.SpotifyLiked -> SpotifyCollectionIDs.LIKED
        Page.SoundCloudLikes -> SoundCloudIDs.LIKES
        is Page.Playlist -> item.playlist.id
        is Page.LocalFolder -> item.id
        else -> null
    }

    // Order and playing

    fun order(item: Page): TrackOrder = cacheKey(item)?.let { sortOrders[it] }?.let(TrackOrder::from) ?: TrackOrder.Original

    fun setOrder(order: TrackOrder, item: Page) {
        val key = cacheKey(item) ?: return
        sortOrders = if (order == TrackOrder.Original) sortOrders - key else sortOrders + (key to order.rawValue)
        Prefs.setValue(MapSerializer(String.serializer(), String.serializer()), Preferences.SORT_ORDERS, sortOrders)
    }

    /** The sections the library shows: those of the accounts signed in, and the playlists on this phone. */
    val shownSidebarSections: Set<SidebarSection>
        get() {
            val shown = mutableSetOf(SidebarSection.local, SidebarSection.files)
            if (spotifyUser != null) shown.add(SidebarSection.spotify)
            if (youtubeAccount != null) shown.add(SidebarSection.youtubeMusic)
            if (soundCloudAccount != null) shown.add(SidebarSection.soundCloud)
            return shown
        }

    fun moveSidebarSection(section: SidebarSection, direction: SidebarSection.Direction) =
        arrangeSidebarSections(SidebarSection.moving(section, direction, sidebarSections, shownSidebarSections))

    fun moveSidebarSection(section: SidebarSection, edge: SidebarSection.Direction, toEdge: Boolean) =
        arrangeSidebarSections(if (toEdge) SidebarSection.moving(section, edge, sidebarSections)
            else SidebarSection.moving(section, edge, sidebarSections, shownSidebarSections))

    /** Puts the sections shown in the order dragged into place in the library. */
    fun placeSidebarSections(shownOrder: List<SidebarSection>) =
        arrangeSidebarSections(SidebarSection.arranging(shownOrder, sidebarSections, shownSidebarSections))

    fun resetSidebarSections() = arrangeSidebarSections(SidebarSection.entries.toList())

    fun arrangeSidebarSections(order: List<SidebarSection>) {
        sidebarSections = order
        if (order == SidebarSection.entries.toList()) Prefs.remove(Preferences.SIDEBAR_SECTIONS)
        else Prefs.setString(Preferences.SIDEBAR_SECTIONS, order.joinToString(",") { it.name })
    }

    /** What the listening history notes a song as played from. */
    fun context(item: Page): Music? = when (item) {
        Page.SpotifyLiked -> Music(id = SpotifyCollectionIDs.LIKED, title = "Liked Songs", subtitle = "Spotify", kind = MusicKind.playlist)
        Page.SoundCloudLikes -> Music(id = SoundCloudIDs.LIKES, title = "Likes", subtitle = "SoundCloud", kind = MusicKind.playlist)
        is Page.Playlist -> item.playlist
        is Page.LocalFolder -> LocalFiles.music(item.id)
        else -> null
    }

    /** The page of the artist named [name] among the credits of [track]. */
    fun openArtist(name: String, track: Music) =
        open(Page.Artist(ArtistRef(name, track = track.id.takeIf { it.startsWith("spotify:track:") })))

    /** The page of a playlist, album or artist. */
    fun page(music: Music): Page {
        if (music.id == SpotifyCollectionIDs.LIKED) return Page.SpotifyLiked
        if (music.id == SoundCloudIDs.LIKES) return Page.SoundCloudLikes
        if (music.id.startsWith(LocalFileIDs.FOLDER)) return Page.LocalFolder(music.id)
        if (music.kind == MusicKind.artist) return Page.Artist(ArtistRef(music.title, music.id.takeIf { it.startsWith("spotify:artist:") }))
        // The library's own row.
        val library = spotifyPlaylists + youtubePlaylists + soundCloudPlaylists + local.all.map { it.music }
        return Page.Playlist(library.firstOrNull { it.id == music.id } ?: music)
    }

    /** Whether [playlist] can still be opened: not removed, and its account still signed in. */
    fun canOpen(playlist: Music): Boolean {
        if (playlist.id == SoundCloudIDs.LIKES) return soundCloudAccount != null
        return when (playlist.source) {
            MusicSource.local -> local.playlist(playlist.id) != null
            MusicSource.file -> playlist.id == LocalFileIDs.ADDED_FILES || LocalFiles.folder(playlist.id) != null
            MusicSource.spotify -> spotifyUser != null
            MusicSource.youtubeMusic, MusicSource.soundCloud -> true
        }
    }

    /** Plays a whole collection in its chosen order, reading it first if needed. */
    fun play(item: Page, shuffled: Boolean = false, startAt: Int = 0) {
        if (!item.isCollection) return
        playRequest++
        val request = playRequest
        startingPlayback = item
        scope.launch {
            try {
                val tracks = trackList(item).ordered(order(item))
                if (request != playRequest) return@launch
                if (tracks.isEmpty()) {
                    notice = Notice("Nothing to Play", "This list has no songs.")
                    return@launch
                }
                Player.play(tracks, startAt, context(item), shuffled)
            } catch (cancelled: CancellationException) {
                throw cancelled
            } catch (error: Exception) {
                if (request == playRequest) notice = Notice("Couldn’t Play", error.message ?: "")
            } finally {
                if (request == playRequest) startingPlayback = null
            }
        }
    }

    // Local playlists

    /** Makes a local playlist of [tracks] and opens it unless told not to. A blank name becomes "New Playlist". */
    fun createLocalPlaylist(name: String, tracks: List<Music> = emptyList(), opening: Boolean = true): LocalPlaylist {
        val playlist = local.add(name.trim().ifEmpty { "New Playlist" }, emptyList())
        local.add(tracks, playlist.id)
        val made = local.playlist(playlist.id) ?: playlist
        if (opening) open(Page.Playlist(made.music))
        return made
    }

    /** A local playlist as a CSV file in Melo's format: its name, a file name for it and its text. */
    fun playlistCsv(id: String): Triple<String, String, String>? {
        val playlist = local.playlist(id) ?: return null
        val text = PlaylistCsv.write(playlist.name, playlist.tracks) { LocalFiles.file(it.id)?.uri }
        val fileName = playlist.name.replace("/", "-").replace(":", "-") + ".csv"
        return Triple(playlist.name, fileName, text)
    }

    /** Adds the playlists of CSV files exported from Melo or another Unify, and opens the first. */
    fun importPlaylists(files: List<Pair<String, ByteArray>>) {
        val added = mutableListOf<LocalPlaylist>()
        var skipped = 0
        val problems = mutableListOf<String>()
        for ((name, data) in files) {
            try {
                val found = PlaylistCsv.read(data, name.substringBeforeLast("."))
                added.add(local.add(found.name, found.tracks))
                skipped += found.skipped
            } catch (error: Exception) {
                problems.add("$name: ${error.message}")
            }
        }
        added.firstOrNull()?.let { open(Page.Playlist(it.music)) }
        if (skipped > 0) problems.add("${formatSongCount(skipped)} left out: files on another device and add-on tracks cannot play on the $DEVICE_NAME.")
        if (problems.isNotEmpty()) notice = Notice(if (added.isEmpty()) "Import Failed" else "Imported With Exceptions", problems.joinToString("\n"))
    }

    /** Takes rows of the page out of a local playlist: [rows] are places in the list as the page orders it. */
    fun removeRows(rows: Set<Int>, id: String) {
        val playlist = local.playlist(id) ?: return
        val listed = TrackList(playlist.tracks).places(order(Page.Playlist(playlist.music)))
        local.removeAt(rows.filter { it in listed.indices }.map { listed[it] }.toSet(), id)
    }

    // Local audio files

    /** Adds audio files chosen on their own to Added Files, or to the local playlist [playlistID]. */
    fun addLocalFiles(uris: List<Uri>, playlistID: String? = null) {
        scope.launch {
            val addition = LocalFiles.addFiles(uris)
            finishAdding(addition, playlistID, LocalFileIDs.ADDED_FILES)
        }
    }

    /** Adds a folder of audio files, searched with its subfolders. */
    fun addLocalFolder(tree: Uri) {
        scope.launch {
            val addition = LocalFiles.addFolder(tree)
            finishAdding(addition, null, addition.folders.firstOrNull())
        }
    }

    private fun finishAdding(addition: LocalFiles.Addition, playlistID: String?, shown: String?) {
        if (playlistID != null) local.add(addition.tracks, playlistID)
        else if (shown != null && (addition.tracks.isNotEmpty() || addition.folders.isNotEmpty())) open(Page.LocalFolder(shown))
        val skipped = addition.skipped
        if (addition.tracks.isEmpty() && skipped.isEmpty() && addition.folders.isEmpty()) {
            notice = Notice("No Audio Files", "There are no audio files among the items chosen.")
        } else if (skipped.isNotEmpty()) {
            val names = skipped.take(8).joinToString("\n") + if (skipped.size > 8) "\n…" else ""
            notice = Notice(if (addition.tracks.isEmpty()) "Files Not Added" else "Some Files Not Added",
                "These files cannot be played on this $DEVICE_NAME:\n$names")
        }
    }

    /** Searches an added folder again; files gone from it leave the local playlists too. */
    suspend fun rescanLocalFolder(id: String) = dropFromPlaylists(LocalFiles.rescan(id))

    /** Stops listing an added folder; its files leave the local playlists too, and stay where they are. */
    fun removeLocalFolder(id: String) = dropFromPlaylists(LocalFiles.removeFolder(id))

    private fun dropFromPlaylists(trackIDs: List<String>) {
        if (trackIDs.isEmpty()) return
        val gone = trackIDs.map { Music(id = it, title = "", subtitle = "", kind = MusicKind.track) }
        for (playlist in local.all) if (gone.any(playlist::contains)) local.remove(gone, playlist.id)
    }

    /** Takes files out of Local Audio Files and out of the local playlists; the files stay where they are. */
    fun removeLocalFiles(tracks: List<Music>) {
        val files = tracks.filter { it.isLocalFile }
        if (files.isEmpty()) return
        for (playlist in local.all) if (files.any(playlist::contains)) local.remove(files, playlist.id)
        LocalFiles.remove(files.map { it.id }.toSet())
    }

    fun renameLocalPlaylist(id: String, name: String) = local.rename(id, name)

    fun removeLocalPlaylist(id: String) = local.remove(id)

    // Adding to the services' playlists

    /** The Spotify playlists songs can be added to: those of the account signed in. */
    val editableSpotifyPlaylists: List<Music> get() = spotifyUser?.let { user -> spotifyPlaylists.filter { it.owner == user } } ?: emptyList()

    /** The SoundCloud playlists songs can be added to: those the account made. */
    val editableSoundCloudPlaylists: List<Music>
        get() = soundCloudAccount?.let { account -> soundCloudPlaylists.filter { it.owner == account.id.toString() } } ?: emptyList()

    fun canAddToSpotify(tracks: List<Music>) = spotifyUser != null && tracks.isNotEmpty() && tracks.all { it.id.startsWith("spotify:track:") }
    fun canAddToYouTube(tracks: List<Music>) = youtubeAccount != null && tracks.isNotEmpty() && tracks.all { it.id.startsWith(YouTubeIDs.TRACK) }
    fun canAddToSoundCloud(tracks: List<Music>) = soundCloudAccount != null && tracks.isNotEmpty() && tracks.all { it.id.startsWith(SoundCloudIDs.TRACK) }

    /** The YouTube Music playlists [tracks] can go to, with whether each already has them all. */
    suspend fun youtubePlaylistChoices(tracks: List<Music>): List<Pair<Music, Boolean>> =
        YouTubeAccount.addOptions(tracks.map { it.id.removePrefix(YouTubeIDs.TRACK) }).map { option ->
            val id = YouTubeIDs.PLAYLIST + option.playlistID
            (youtubePlaylists.firstOrNull { it.id == id } ?: Music(id = id, title = option.title, subtitle = "", kind = MusicKind.playlist)) to option.containsAll
        }

    suspend fun addToSpotifyPlaylist(tracks: List<Music>, playlist: Music) {
        SpotifyCatalog.addTracks(tracks.map { it.id }, playlist.id)
        keepAdded(tracks, playlist)
    }

    suspend fun addToYouTubePlaylist(tracks: List<Music>, playlist: Music) {
        YouTubeAccount.add(tracks.map { it.id.removePrefix(YouTubeIDs.TRACK) }, playlist.id)
        keepAdded(tracks, playlist)
    }

    suspend fun addToSoundCloudPlaylist(tracks: List<Music>, playlist: Music) {
        val id = playlist.id.removePrefix(SoundCloudIDs.PLAYLIST).toLongOrNull() ?: throw SoundCloudFailure("This is not a SoundCloud playlist.")
        SoundCloud.add(tracks.mapNotNull { it.id.removePrefix(SoundCloudIDs.TRACK).toLongOrNull() }, id)
        keepAdded(tracks, playlist)
    }

    /** The songs just added to a service's playlist join the list kept here, if it was read. */
    private fun keepAdded(tracks: List<Music>, playlist: Music) {
        val list = trackCache[playlist.id] ?: return
        val dated = list.addedAt.size == list.tracks.size && list.addedAt.isNotEmpty()
        val updated = list.copy(tracks = list.tracks + tracks,
            addedAt = if (dated) list.addedAt + List(tracks.size) { System.currentTimeMillis() } else list.addedAt)
        trackCache[playlist.id] = updated
        Downloads.update(playlist, updated.tracks)
        trackCacheEdits++
    }

    /** Searches the chosen services at once; a service that fails leaves the others' results. Audio files on this phone come first. */
    suspend fun search(query: String, sources: Set<MusicSource>): SearchResults {
        val text = query.trim()
        if (text.isEmpty()) return SearchResults()
        val files = if (MusicSource.file in sources) LocalFiles.tracks.let { all -> TrackSearch.places(all, text).map { all[it] } } else emptyList()
        val spotifyOn = MusicSource.spotify in sources && spotifyUser != null
        val results = coroutineScope {
            listOf(
                "Spotify" to async { if (spotifyOn) runCatching { SpotifyCatalog.search(text) } else Result.success(emptyList()) },
                "YouTube Music" to async { if (MusicSource.youtubeMusic in sources) runCatching { YouTubeMusic.search(text) } else Result.success(emptyList()) },
                "SoundCloud" to async { if (MusicSource.soundCloud in sources) runCatching { SoundCloud.searchTracks(text) } else Result.success(emptyList()) },
                // An extra, like the music videos among the songs: without it the songs still show.
                PLAYLISTS to async {
                    if (MusicSource.youtubeMusic in sources) runCatching { YouTubeMusic.searchPlaylists(text) } else Result.success(emptyList())
                },
            ).map { (label, result) -> label to result.await() }
        }
        val tracks = mutableListOf<Music>()
        var artists = emptyList<Music>()
        val playlists = mutableListOf<Music>()
        val errors = mutableListOf<String>()
        for ((label, result) in results) {
            result.onSuccess { found ->
                tracks += found.filter { it.kind == MusicKind.track }
                if (label == "Spotify") artists = found.filter { it.kind == MusicKind.artist }.take(SEARCHED_ARTISTS)
                playlists += found.filter { it.kind == MusicKind.playlist }.take(SEARCHED_PLAYLISTS)
            }
            result.onFailure {
                if (it is CancellationException) throw it
                android.util.Log.w("UnifySearch", "$label search failed", it)
                if (label != PLAYLISTS) errors.add("$label: ${it.message ?: it.javaClass.simpleName}")
            }
        }
        return SearchResults(SearchResults.interleave(files + tracks), artists, SearchResults.interleave(playlists), errors)
    }

    /** How many artists a search shows at most. */
    private const val SEARCHED_ARTISTS = 12
    /** How many playlists of each service a search shows at most. */
    private const val SEARCHED_PLAYLISTS = 12
    private const val PLAYLISTS = "YouTube Music playlists"

    // Spotify

    fun signInSpotify(email: String) = startSpotifySignIn { code -> SpotifySession.signIn(email, code) }

    fun signInSpotify(username: String, password: String) = startSpotifySignIn { code -> SpotifySession.signIn(username, password, code) }

    private fun startSpotifySignIn(run: suspend (suspend (Int) -> String) -> Unit) {
        spotifySignIn = SpotifySignIn.Working
        scope.launch {
            try {
                run { length -> askCode(length) }
                spotifyUser = SpotifySession.username
                spotifySignIn = SpotifySignIn.Idle
                refreshSpotify()
                refreshLikes()
            } catch (error: Exception) {
                codeRequest = null
                spotifySignIn = SpotifySignIn.Failed(error.message ?: "Sign-in failed.")
            }
        }
    }

    private suspend fun askCode(length: Int): String {
        codeRequest?.cancel()
        val request = CompletableDeferred<String>()
        codeRequest = request
        spotifySignIn = SpotifySignIn.AwaitingCode(length)
        return request.await()
    }

    fun submitSpotifyCode(code: String) {
        val request = codeRequest ?: return
        codeRequest = null
        spotifySignIn = SpotifySignIn.Working
        request.complete(code.trim())
    }

    fun cancelSpotifySignIn() {
        codeRequest?.completeExceptionally(SpotifyFailure("Sign-in cancelled."))
        codeRequest = null
        spotifySignIn = SpotifySignIn.Idle
    }

    /** Signs Spotify in with the code and ID token Google returned in the browser. */
    suspend fun connectSpotifyGoogle(code: String?, idToken: String?) {
        spotifySignIn = SpotifySignIn.Working
        try {
            SpotifySession.signInGoogle(code, idToken, SpotifyGoogle.REDIRECT_URI)
            spotifyUser = SpotifySession.username
            spotifySignIn = SpotifySignIn.Idle
            refreshSpotify()
            scope.launch { refreshLikes() }
        } catch (error: Exception) {
            spotifySignIn = SpotifySignIn.Failed(error.message ?: "Sign-in failed.")
            throw error
        }
    }

    private suspend fun refreshSpotifyProfile() {
        val profile = runCatching { SpotifyCatalog.profile() }.getOrNull() ?: return
        if (profile.username != spotifyUser) return
        spotifyProfile = profile
        Prefs.setValue(SpotifyProfile.serializer(), "spotify.profile", profile)
    }

    fun signOutSpotify() {
        SpotifySession.signOut()
        spotifyUser = null
        spotifyProfile = null
        Prefs.remove("spotify.profile")
        spotifyPlaylists = emptyList()
        saveLibrary()
        clearCache("spotify:")
        scope.launch { refreshLikes() }
    }

    // YouTube Music

    suspend fun connectYouTube(cookie: String, visitorData: String?, dataSyncID: String?) {
        youtubeAccount = YouTubeAccount.connect(cookie, visitorData, dataSyncID)
        // The suggestions become the account's own.
        scope.launch { home.refresh(force = true) }
        refreshYouTube()
        scope.launch { refreshLikes() }
    }

    fun signOutYouTube() {
        YouTubeAccount.signOut()
        youtubeAccount = null
        youtubePlaylists = emptyList()
        saveLibrary()
        clearCache(YouTubeIDs.PREFIX)
        scope.launch { home.refresh(force = true) }
        scope.launch { refreshLikes() }
    }

    // SoundCloud

    suspend fun connectSoundCloud(token: String, refreshToken: String?) {
        soundCloudAccount = SoundCloud.connect(token, refreshToken)
        clearCache(SoundCloudIDs.PREFIX)
        refreshSoundCloud()
        scope.launch { refreshLikes() }
    }

    fun signOutSoundCloud() {
        SoundCloud.signOut()
        soundCloudAccount = null
        soundCloudPlaylists = emptyList()
        saveLibrary()
        clearCache(SoundCloudIDs.PREFIX)
        scope.launch { refreshLikes() }
    }

    private fun clearCache(prefix: String) {
        trackCache.keys.removeAll { it.startsWith(prefix) }
        trackLoads.keys.removeAll { it.startsWith(prefix) }
        trackCacheEdits++
    }

    // Library pages, as the phone, the car and the shortcuts list them

    /** A list's name, as the library lists it. */
    fun title(page: Page): String = when (page) {
        Page.SpotifyLiked -> "Liked Songs"
        Page.SoundCloudLikes -> "SoundCloud Likes"
        is Page.LocalFolder -> LocalFiles.name(page.id)
        // A local playlist's name can change while its page is open.
        is Page.Playlist -> local.playlist(page.playlist.id)?.name ?: page.playlist.title
        is Page.Artist -> page.artist.name
        Page.Home -> "Home"
        Page.Search -> "Search"
        Page.Settings -> "Settings"
        Page.Accounts -> "Accounts"
        Page.Equalizer -> "Equalizer"
    }

    /** Where a list comes from and whose it is. */
    fun subtitle(page: Page): String = when (page) {
        Page.SpotifyLiked -> "Spotify"
        Page.SoundCloudLikes -> "SoundCloud"
        is Page.LocalFolder -> if (page.id == LocalFileIDs.ADDED_FILES) "On This Phone" else "Folder on This Phone"
        is Page.Playlist -> listOf(page.playlist.source.label, owner(page.playlist)).filter { it.isNotEmpty() }.joinToString(" · ")
        is Page.Artist -> "Songs you’ve played by"
        else -> ""
    }

    /** Your own Spotify playlists show your display name rather than your generated username. */
    private fun owner(playlist: Music): String {
        if (playlist.source == MusicSource.local) return ""
        val owner = playlist.owner ?: return playlist.subtitle
        val profile = spotifyProfile
        if (profile != null && playlist.source == MusicSource.spotify && owner == profile.username) return profile.displayName ?: owner
        return owner
    }

    /** Lists to get back to: the likes, the playlists played lately, then the rest of the library, as far as [limit]. */
    fun shortcutPages(limit: Int = 8): List<Page> {
        val pages = mutableListOf<Page>()
        if (spotifyUser != null) pages.add(Page.SpotifyLiked)
        if (soundCloudAccount != null) pages.add(Page.SoundCloudLikes)
        val played = history.recentPlaylists(limit).filter(::canOpen)
        val owned = local.all.map { it.music } + spotifyPlaylists + youtubePlaylists + soundCloudPlaylists
        for (playlist in played + owned) {
            if (pages.size >= limit) break
            val page = page(playlist)
            if (page !in pages) pages.add(page)
        }
        return pages.take(limit)
    }

    /** The line under a playlist in the library: its song count when it is kept here, else whose it is. */
    fun listDetail(playlist: Music): String = local.playlist(playlist.id)?.let { formatSongCount(it.tracks.size) } ?: playlist.subtitle
}
