package de.arturschwarz.unify.playback

import android.app.PendingIntent
import android.content.Intent
import android.os.Bundle
import androidx.annotation.OptIn
import androidx.media3.common.MediaItem
import androidx.media3.common.MediaMetadata
import androidx.media3.common.util.UnstableApi
import androidx.media3.session.CommandButton
import androidx.media3.session.DefaultMediaNotificationProvider
import androidx.media3.session.SessionCommand
import androidx.media3.session.SessionError
import androidx.media3.session.SessionResult
import androidx.media3.session.LibraryResult
import androidx.media3.session.MediaConstants
import androidx.media3.session.MediaLibraryService
import androidx.media3.session.MediaSession
import com.google.common.collect.ImmutableList
import com.google.common.util.concurrent.Futures
import com.google.common.util.concurrent.ListenableFuture
import de.arturschwarz.unify.MainActivity
import de.arturschwarz.unify.R
import de.arturschwarz.unify.app.AppModel
import de.arturschwarz.unify.app.CarContent
import de.arturschwarz.unify.app.CarRow
import de.arturschwarz.unify.app.CarSection
import de.arturschwarz.unify.app.Page
import de.arturschwarz.unify.core.LocalFileIDs
import de.arturschwarz.unify.core.Music
import de.arturschwarz.unify.core.MusicKind
import androidx.compose.runtime.snapshotFlow
import kotlinx.coroutines.flow.distinctUntilChanged
import kotlinx.coroutines.flow.drop
import kotlinx.coroutines.guava.future
import kotlinx.coroutines.launch

/**
 * The media session's home: it keeps playback going with the screen off and in the background, shows
 * the notification, and gives Android Auto Home and the Library to browse, search to search with, and
 * the familiar Now Playing screen with the queue, shuffle and repeat.
 */
@OptIn(UnstableApi::class)
class PlaybackService : MediaLibraryService() {
    private var session: MediaLibrarySession? = null
    /** The lists last shown in the car, so a song chosen there plays with the songs of its section. */
    private val shown = HashMap<String, List<CarSection>>()
    private val pages = HashMap<String, Page>()
    private val searches = HashMap<String, List<Music>>()
    private var following: kotlinx.coroutines.Job? = null

    private var shownButtons: Pair<Boolean, RepeatMode>? = null

    private fun buttons(): List<CommandButton> {
        val shuffle = CommandButton.Builder(if (Player.isShuffled) CommandButton.ICON_SHUFFLE_ON else CommandButton.ICON_SHUFFLE_OFF)
            .setDisplayName(if (Player.isShuffled) "Shuffle On" else "Shuffle Off")
            .setSessionCommand(SessionCommand(SHUFFLE, Bundle.EMPTY))
            .setSlots(CommandButton.SLOT_BACK_SECONDARY, CommandButton.SLOT_OVERFLOW)
            .build()
        val repeat = CommandButton.Builder(when (Player.repeatMode) {
            RepeatMode.off -> CommandButton.ICON_REPEAT_OFF
            RepeatMode.all -> CommandButton.ICON_REPEAT_ALL
            RepeatMode.one -> CommandButton.ICON_REPEAT_ONE
        })
            .setDisplayName(when (Player.repeatMode) {
                RepeatMode.off -> "Repeat Off"
                RepeatMode.all -> "Repeat All"
                RepeatMode.one -> "Repeat One"
            })
            .setSessionCommand(SessionCommand(REPEAT, Bundle.EMPTY))
            .setSlots(CommandButton.SLOT_FORWARD_SECONDARY, CommandButton.SLOT_OVERFLOW)
            .build()
        return listOf(shuffle, repeat)
    }

    private fun updateButtons() {
        val state = Player.isShuffled to Player.repeatMode
        if (state == shownButtons) return
        shownButtons = state
        session?.setMediaButtonPreferences(buttons())
    }

    private fun rowKey(row: CarRow): String = when (row) {
        is CarRow.PageRow -> row.page.identity + "|" + row.detail
        is CarRow.Track -> row.music.id
    }

    override fun onCreate() {
        super.onCreate()
        AppModel.start()
        val player = SessionPlayer(Requests())
        val open = PendingIntent.getActivity(this, 0, Intent(this, MainActivity::class.java).addFlags(Intent.FLAG_ACTIVITY_SINGLE_TOP),
            PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT)
        session = MediaLibrarySession.Builder(this, player, Library())
            .setSessionActivity(open)
            .build()
        setMediaNotificationProvider(DefaultMediaNotificationProvider.Builder(this).build().apply { setSmallIcon(R.drawable.ic_notification) })
        // Shuffle and repeat, as CarPlay's Now Playing has them: in the car and in the notification.
        Player.observers.add(::updateButtons)
        updateButtons()
        // The car's lists follow the model as it changes: an account signed in on the phone, a song played, Home loaded.
        following = AppModel.scope.launch {
            for ((tab, content) in listOf(HOME to { CarContent.home() }, LIBRARY to { CarContent.library() })) {
                launch {
                    snapshotFlow { content().map { section -> section.title to section.rows.map(::rowKey) } }
                        .distinctUntilChanged()
                        .drop(1)
                        .collect { sections -> session?.notifyChildrenChanged(tab, sections.sumOf { it.second.size }, null) }
                }
            }
        }
    }

    override fun onGetSession(controllerInfo: MediaSession.ControllerInfo): MediaLibrarySession? = session

    override fun onTaskRemoved(rootIntent: Intent?) {
        Player.saveResume()
        // Swiped away while paused: the service goes too. Playing, the music goes on.
        if (!Player.isPlaying) stopSelf()
    }

    override fun onDestroy() {
        following?.cancel()
        Player.observers.remove(::updateButtons)
        Player.saveResume()
        session?.run {
            val sessionPlayer = player
            release()
            sessionPlayer.release()
            session = null
        }
        super.onDestroy()
    }

    private inner class Requests : SessionPlayer.SessionRequests {
        override fun play(item: MediaItem): ListenableFuture<*> = AppModel.scope.future {
            item.requestMetadata.searchQuery?.let {
                CarContent.playSearch(it)
                return@future
            }
            val parts = item.mediaId.split("|")
            when (parts.firstOrNull()) {
                "queue" -> parts.getOrNull(1)?.toIntOrNull()?.let(Player::jump)
                "resume" -> Player.playRestored()
                "shuffle" -> pageFor(parts.drop(1).joinToString("|"))?.let { AppModel.play(it, shuffled = true) }
                "page" -> pageFor(parts.drop(1).joinToString("|"))?.let { AppModel.play(it) }
                "track" -> {
                    val place = parts.lastOrNull()?.toIntOrNull() ?: 0
                    pageFor(parts.subList(1, parts.size - 1).joinToString("|"))?.let { AppModel.play(it, startAt = place) }
                }
                "row" -> {
                    // A song of a Home or Library section: the section's songs play from it.
                    val section = shown[parts.getOrNull(1)]?.getOrNull(parts.getOrNull(2)?.toIntOrNull() ?: -1)
                    val row = section?.rows?.getOrNull(parts.getOrNull(3)?.toIntOrNull() ?: -1) as? CarRow.Track
                    if (section != null && row != null) Player.play(section.tracks, section.tracks.indexOf(row.music))
                }
                "search" -> {
                    val found = searches[parts.getOrNull(1)] ?: emptyList()
                    val place = parts.getOrNull(2)?.toIntOrNull() ?: 0
                    if (found.isNotEmpty()) Player.play(found, place)
                }
            }
            Unit
        }

        override fun addToQueue(mediaIds: List<String>) {
            val songs = mediaIds.mapNotNull { id ->
                val parts = id.split("|")
                if (parts.firstOrNull() == "search") searches[parts.getOrNull(1)]?.getOrNull(parts.getOrNull(2)?.toIntOrNull() ?: -1) else null
            }
            Player.addToQueue(songs)
        }
    }

    /** The page a car row names: one shown before, or one of the library by its identity. */
    private fun pageFor(identity: String): Page? {
        pages[identity]?.let { return it }
        val model = AppModel
        return when {
            identity == Page.SpotifyLiked.identity -> Page.SpotifyLiked
            identity == Page.SoundCloudLikes.identity -> Page.SoundCloudLikes
            identity.startsWith("folder.") -> Page.LocalFolder(identity.removePrefix("folder."))
            identity.startsWith("playlist.") -> {
                val id = identity.removePrefix("playlist.")
                val library = model.spotifyPlaylists + model.youtubePlaylists + model.soundCloudPlaylists + model.local.all.map { it.music }
                // An album or playlist from Home, known after a restart by its id alone: it is read by that.
                Page.Playlist(library.firstOrNull { it.id == id } ?: Music(id = id, title = "Playlist", subtitle = "",
                    kind = if (id.startsWith("spotify:album:")) MusicKind.album else MusicKind.playlist))
            }
            else -> null
        }
    }

    private inner class Library : MediaLibrarySession.Callback {
        override fun onConnect(session: MediaSession, controller: MediaSession.ControllerInfo): MediaSession.ConnectionResult {
            val commands = MediaSession.ConnectionResult.DEFAULT_SESSION_AND_LIBRARY_COMMANDS.buildUpon()
                .add(SessionCommand(SHUFFLE, Bundle.EMPTY)).add(SessionCommand(REPEAT, Bundle.EMPTY)).build()
            return MediaSession.ConnectionResult.AcceptedResultBuilder(session)
                .setAvailableSessionCommands(commands)
                .setMediaButtonPreferences(buttons())
                .build()
        }

        override fun onCustomCommand(session: MediaSession, controller: MediaSession.ControllerInfo, customCommand: SessionCommand,
                                     args: Bundle): ListenableFuture<SessionResult> {
            when (customCommand.customAction) {
                SHUFFLE -> Player.toggleShuffle()
                REPEAT -> Player.cycleRepeat()
                else -> return Futures.immediateFuture(SessionResult(SessionError.ERROR_NOT_SUPPORTED))
            }
            return Futures.immediateFuture(SessionResult(SessionResult.RESULT_SUCCESS))
        }

        override fun onGetLibraryRoot(session: MediaLibrarySession, browser: MediaSession.ControllerInfo,
                                      params: LibraryParams?): ListenableFuture<LibraryResult<MediaItem>> {
            val extras = Bundle().apply {
                putBoolean("android.media.browse.SEARCH_SUPPORTED", true)
                putInt(MediaConstants.EXTRAS_KEY_CONTENT_STYLE_BROWSABLE, MediaConstants.EXTRAS_VALUE_CONTENT_STYLE_GRID_ITEM)
                putInt(MediaConstants.EXTRAS_KEY_CONTENT_STYLE_PLAYABLE, MediaConstants.EXTRAS_VALUE_CONTENT_STYLE_LIST_ITEM)
            }
            val root = folder(ROOT, "Unify")
            return Futures.immediateFuture(LibraryResult.ofItem(root, LibraryParams.Builder().setExtras(extras).build()))
        }

        override fun onGetItem(session: MediaLibrarySession, browser: MediaSession.ControllerInfo, mediaId: String): ListenableFuture<LibraryResult<MediaItem>> =
            Futures.immediateFuture(LibraryResult.ofItem(folder(mediaId, mediaId), null))

        override fun onGetChildren(session: MediaLibrarySession, browser: MediaSession.ControllerInfo, parentId: String, page: Int, pageSize: Int,
                                   params: LibraryParams?): ListenableFuture<LibraryResult<ImmutableList<MediaItem>>> = AppModel.scope.future {
            val items: List<MediaItem> = when {
                parentId == ROOT -> listOf(folder(HOME, "Home", tab = true), folder(LIBRARY, "Library", tab = true))
                parentId == HOME -> sections(HOME, CarSection.limited(CarContent.home(), 120, 12))
                parentId == LIBRARY -> sections(LIBRARY, CarContent.library())
                parentId.startsWith("page|") -> pageChildren(parentId.removePrefix("page|"))
                else -> emptyList()
            }
            val from = (page * pageSize).coerceAtLeast(0)
            val slice = if (pageSize in 1 until Int.MAX_VALUE) items.drop(from).take(pageSize) else items
            LibraryResult.ofItemList(ImmutableList.copyOf(slice), params)
        }

        override fun onSearch(session: MediaLibrarySession, browser: MediaSession.ControllerInfo, query: String,
                              params: LibraryParams?): ListenableFuture<LibraryResult<Void>> = AppModel.scope.future {
            searches[query] = CarContent.search(query)
            session.notifySearchResultChanged(browser, query, searches[query]?.size ?: 0, params)
            LibraryResult.ofVoid()
        }

        override fun onGetSearchResult(session: MediaLibrarySession, browser: MediaSession.ControllerInfo, query: String, page: Int, pageSize: Int,
                                       params: LibraryParams?): ListenableFuture<LibraryResult<ImmutableList<MediaItem>>> {
            val found = searches[query] ?: emptyList()
            val items = found.mapIndexed { index, music -> SessionPlayer.mediaItem(music, "search|$query|$index", playable = true) }
            val slice = if (pageSize in 1 until Int.MAX_VALUE) items.drop(page * pageSize).take(pageSize) else items
            return Futures.immediateFuture(LibraryResult.ofItemList(ImmutableList.copyOf(slice), params))
        }

        override fun onAddMediaItems(mediaSession: MediaSession, controller: MediaSession.ControllerInfo,
                                     mediaItems: MutableList<MediaItem>): ListenableFuture<MutableList<MediaItem>> =
            Futures.immediateFuture(mediaItems)

        override fun onSetMediaItems(mediaSession: MediaSession, controller: MediaSession.ControllerInfo, mediaItems: MutableList<MediaItem>,
                                     startIndex: Int, startPositionMs: Long): ListenableFuture<MediaSession.MediaItemsWithStartPosition> =
            Futures.immediateFuture(MediaSession.MediaItemsWithStartPosition(mediaItems, startIndex, startPositionMs))

        /** After a restart, the system's "resume" plays what played last. */
        override fun onPlaybackResumption(mediaSession: MediaSession, controller: MediaSession.ControllerInfo, isForPlayback: Boolean
        ): ListenableFuture<MediaSession.MediaItemsWithStartPosition> {
            val saved = Player.resumeState ?: return Futures.immediateFailedFuture(UnsupportedOperationException())
            val music = saved.current ?: return Futures.immediateFailedFuture(UnsupportedOperationException())
            val item = SessionPlayer.mediaItem(music, "resume", playable = true)
            return Futures.immediateFuture(MediaSession.MediaItemsWithStartPosition(listOf(item), 0, (saved.position * 1000).toLong()))
        }
    }

    private fun folder(id: String, title: String, tab: Boolean = false): MediaItem {
        val extras = Bundle()
        if (tab) {
            extras.putInt(MediaConstants.EXTRAS_KEY_CONTENT_STYLE_BROWSABLE, MediaConstants.EXTRAS_VALUE_CONTENT_STYLE_GRID_ITEM)
            extras.putInt(MediaConstants.EXTRAS_KEY_CONTENT_STYLE_PLAYABLE, MediaConstants.EXTRAS_VALUE_CONTENT_STYLE_LIST_ITEM)
        }
        return MediaItem.Builder().setMediaId(id).setMediaMetadata(
            MediaMetadata.Builder().setTitle(title).setIsBrowsable(true).setIsPlayable(false)
                .setMediaType(MediaMetadata.MEDIA_TYPE_FOLDER_MIXED).setExtras(extras).build()
        ).build()
    }

    private fun sections(tab: String, sections: List<CarSection>): List<MediaItem> {
        shown[tab] = sections
        return sections.flatMapIndexed { sectionIndex, section ->
            section.rows.mapIndexed { rowIndex, row ->
                when (row) {
                    is CarRow.PageRow -> pageItem(row.page, row.detail, section.title)
                    is CarRow.Track -> SessionPlayer.mediaItem(row.music, "row|$tab|$sectionIndex|$rowIndex", playable = true, group = section.title)
                }
            }
        }
    }

    private fun pageItem(page: Page, detail: String, group: String?): MediaItem {
        pages[page.identity] = page
        val model = AppModel
        val title = model.title(page)
        val music = model.context(page) ?: Music(id = page.identity, title = title, subtitle = detail, kind = MusicKind.playlist)
        val covers = (page as? Page.Playlist)?.let { model.cover(it.playlist) } ?: emptyList()
        return SessionPlayer.mediaItem(music.copy(title = title), "page|${page.identity}", playable = false, browsable = true, group = group,
            subtitle = detail, artwork = covers.ifEmpty { listOfNotNull(music.imageURL) })
    }

    /** A list's songs: Shuffle first, then each song, which plays the whole list from there. */
    private suspend fun pageChildren(identity: String): List<MediaItem> {
        val page = pageFor(identity) ?: return emptyList()
        if (page is Page.LocalFolder && page.id != LocalFileIDs.ADDED_FILES) AppModel.rescanLocalFolder(page.id)
        val list = runCatching { AppModel.trackList(page) }.getOrNull() ?: return emptyList()
        val tracks = list.ordered(AppModel.order(page))
        if (tracks.isEmpty()) return emptyList()
        val shuffle = SessionPlayer.mediaItem(Music(id = "shuffle", title = "Shuffle", subtitle = AppModel.title(page), kind = MusicKind.playlist),
            "shuffle|$identity", playable = true, artwork = emptyList())
        return listOf(shuffle) + tracks.take(500).mapIndexed { index, music -> SessionPlayer.mediaItem(music, "track|$identity|$index", playable = true) }
    }

    companion object {
        const val ROOT = "root"
        const val HOME = "home"
        const val LIBRARY = "library"
        const val SHUFFLE = "unify.shuffle"
        const val REPEAT = "unify.repeat"
    }
}
