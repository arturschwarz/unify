package de.arturschwarz.unify.playback

import android.os.Bundle
import android.os.Looper
import androidx.annotation.OptIn
import androidx.media3.common.AudioAttributes
import androidx.media3.common.C
import androidx.media3.common.MediaItem
import androidx.media3.common.MediaMetadata
import androidx.media3.common.SimpleBasePlayer
import androidx.media3.common.util.UnstableApi
import com.google.common.util.concurrent.Futures
import com.google.common.util.concurrent.ListenableFuture
import de.arturschwarz.unify.core.Music
import de.arturschwarz.unify.core.MusicKind
import de.arturschwarz.unify.core.MusicSource
import androidx.media3.common.Player as MediaPlayer

/**
 * The player as the media session shows it: the notification, the lock screen, Bluetooth controls,
 * Wear OS and Android Auto all read the queue and the song from here, and their buttons come back as
 * the player's own commands, so shuffle, repeat, Next and Previous behave as they do on the phone.
 */
@OptIn(UnstableApi::class)
class SessionPlayer(private val requests: SessionRequests) : SimpleBasePlayer(Looper.getMainLooper()) {
    /** The part of a long queue shown to the session: from this place on. */
    private var shownFrom = 0
    private var cachedQueue: List<Music>? = null
    private var cachedItems: List<MediaItemData> = emptyList()
    private var cachedFrom = -1

    private val onPlayerChanged: () -> Unit = { invalidateState() }

    init {
        Player.observers.add(onPlayerChanged)
    }

    override fun getState(): State {
        val queue = Player.queue
        val index = Player.index?.takeIf { it in queue.indices }
        val commands = MediaPlayer.Commands.Builder().addAll(
            COMMAND_PLAY_PAUSE, COMMAND_PREPARE, COMMAND_STOP, COMMAND_SEEK_IN_CURRENT_MEDIA_ITEM,
            COMMAND_SEEK_TO_PREVIOUS_MEDIA_ITEM, COMMAND_SEEK_TO_PREVIOUS, COMMAND_SEEK_TO_NEXT_MEDIA_ITEM, COMMAND_SEEK_TO_NEXT,
            COMMAND_SEEK_TO_MEDIA_ITEM, COMMAND_SEEK_TO_DEFAULT_POSITION, COMMAND_SET_SHUFFLE_MODE, COMMAND_SET_REPEAT_MODE,
            COMMAND_GET_CURRENT_MEDIA_ITEM, COMMAND_GET_TIMELINE, COMMAND_GET_METADATA, COMMAND_SET_MEDIA_ITEM,
            COMMAND_CHANGE_MEDIA_ITEMS, COMMAND_GET_AUDIO_ATTRIBUTES, COMMAND_RELEASE,
        ).build()
        val builder = State.Builder()
            .setAvailableCommands(commands)
            .setAudioAttributes(AudioAttributes.Builder().setUsage(C.USAGE_MEDIA).setContentType(C.AUDIO_CONTENT_TYPE_MUSIC).build())
            .setShuffleModeEnabled(Player.isShuffled)
            .setRepeatMode(when (Player.repeatMode) {
                RepeatMode.off -> REPEAT_MODE_OFF
                RepeatMode.all -> REPEAT_MODE_ALL
                RepeatMode.one -> REPEAT_MODE_ONE
            })
        if (index == null) {
            shownFrom = 0
            return builder.setPlaylist(emptyList()).setPlaybackState(STATE_IDLE).setPlayWhenReady(false, PLAY_WHEN_READY_CHANGE_REASON_USER_REQUEST).build()
        }
        // A long queue is shown around the song playing, so every change does not send thousands of songs.
        val from = (index - 100).coerceAtLeast(0)
        val until = minOf(queue.size, from + WINDOW)
        if (queue !== cachedQueue || from != cachedFrom) {
            cachedQueue = queue
            cachedFrom = from
            cachedItems = (from until until).map { place -> itemData(queue[place], place) }
        }
        shownFrom = from
        var items = cachedItems
        val durationMs = (Player.duration * 1000).toLong()
        if (durationMs > 0) {
            items = items.toMutableList().also { list ->
                val place = index - from
                list[place] = list[place].buildUpon().setDurationUs(durationMs * 1000).build()
            }
        }
        val playWhenReady = Player.isPlaying || Player.isLoading
        val state = when {
            Player.isLoading -> STATE_BUFFERING
            Player.engine.currentMediaItem == null -> if (Player.message != null) STATE_IDLE else STATE_READY
            Player.engine.playbackState == MediaPlayer.STATE_BUFFERING -> STATE_BUFFERING
            Player.engine.playbackState == MediaPlayer.STATE_ENDED -> STATE_ENDED
            else -> STATE_READY
        }
        return builder
            .setPlaylist(items)
            .setCurrentMediaItemIndex(index - from)
            .setContentPositionMs { if (Player.engine.currentMediaItem != null) Player.engine.currentPosition else (Player.position * 1000).toLong() }
            .setPlayWhenReady(playWhenReady, PLAY_WHEN_READY_CHANGE_REASON_USER_REQUEST)
            .setPlaybackState(state)
            .setIsLoading(Player.isLoading)
            .build()
    }

    private fun itemData(music: Music, place: Int): MediaItemData =
        MediaItemData.Builder("$place:${music.id}")
            .setMediaItem(mediaItem(music, "queue|$place", playable = true))
            .setDurationUs(if (music.durationMs > 0) music.durationMs * 1000L else C.TIME_UNSET)
            .build()

    override fun handleSetPlayWhenReady(playWhenReady: Boolean): ListenableFuture<*> {
        if (playWhenReady) Player.play() else Player.pause()
        return Futures.immediateVoidFuture()
    }

    override fun handlePrepare(): ListenableFuture<*> = Futures.immediateVoidFuture()

    override fun handleStop(): ListenableFuture<*> {
        Player.pause()
        return Futures.immediateVoidFuture()
    }

    override fun handleSeek(mediaItemIndex: Int, positionMs: Long, seekCommand: Int): ListenableFuture<*> {
        when (seekCommand) {
            COMMAND_SEEK_TO_NEXT, COMMAND_SEEK_TO_NEXT_MEDIA_ITEM -> Player.next()
            COMMAND_SEEK_TO_PREVIOUS, COMMAND_SEEK_TO_PREVIOUS_MEDIA_ITEM -> Player.previous()
            COMMAND_SEEK_IN_CURRENT_MEDIA_ITEM -> Player.seek(positionMs / 1000.0)
            else -> {
                val place = shownFrom + mediaItemIndex
                if (place != Player.index) Player.jump(place)
                else if (positionMs != C.TIME_UNSET) Player.seek(positionMs / 1000.0)
            }
        }
        return Futures.immediateVoidFuture()
    }

    override fun handleSetShuffleModeEnabled(shuffleModeEnabled: Boolean): ListenableFuture<*> {
        if (shuffleModeEnabled != Player.isShuffled) Player.toggleShuffle()
        return Futures.immediateVoidFuture()
    }

    override fun handleSetRepeatMode(repeatMode: Int): ListenableFuture<*> {
        Player.setRepeat(when (repeatMode) {
            REPEAT_MODE_ONE -> RepeatMode.one
            REPEAT_MODE_ALL -> RepeatMode.all
            else -> RepeatMode.off
        })
        return Futures.immediateVoidFuture()
    }

    /** What a controller chose to play (a song or a list in the car, a resumption): the request names it. */
    override fun handleSetMediaItems(mediaItems: MutableList<MediaItem>, startIndex: Int, startPositionMs: Long): ListenableFuture<*> {
        val chosen = mediaItems.getOrNull(startIndex.coerceAtLeast(0)) ?: mediaItems.firstOrNull() ?: return Futures.immediateVoidFuture()
        return requests.play(chosen)
    }

    override fun handleAddMediaItems(index: Int, mediaItems: MutableList<MediaItem>): ListenableFuture<*> {
        requests.addToQueue(mediaItems.map { it.mediaId })
        return Futures.immediateVoidFuture()
    }

    override fun handleRelease(): ListenableFuture<*> {
        Player.observers.remove(onPlayerChanged)
        return Futures.immediateVoidFuture()
    }

    /** How the session's requests reach the app: playing what a controller chose, and adding songs to the queue. */
    interface SessionRequests {
        fun play(item: MediaItem): ListenableFuture<*>
        fun addToQueue(mediaIds: List<String>)
    }

    companion object {
        const val WINDOW = 400

        /** [music] as the session and the car list it, with its cover served by this app. */
        fun mediaItem(music: Music, mediaId: String, playable: Boolean, browsable: Boolean = false, group: String? = null,
                      subtitle: String? = null, artwork: List<String>? = null): MediaItem {
            val extras = Bundle()
            group?.let { extras.putString(androidx.media3.session.MediaConstants.EXTRAS_KEY_CONTENT_STYLE_GROUP_TITLE, it) }
            val covers = artwork ?: listOfNotNull(music.imageURL)
            val metadata = MediaMetadata.Builder()
                .setTitle(music.title)
                .setArtist(subtitle ?: music.subtitle)
                .setSubtitle(subtitle ?: music.subtitle)
                .setAlbumTitle(music.album.ifEmpty { null })
                .setDisplayTitle(music.title)
                .setIsPlayable(playable)
                .setIsBrowsable(browsable)
                .setMediaType(when {
                    music.kind == MusicKind.track -> MediaMetadata.MEDIA_TYPE_MUSIC
                    music.kind == MusicKind.album -> MediaMetadata.MEDIA_TYPE_ALBUM
                    music.kind == MusicKind.artist -> MediaMetadata.MEDIA_TYPE_ARTIST
                    else -> MediaMetadata.MEDIA_TYPE_PLAYLIST
                })
                .setArtworkUri(ArtworkProvider.uri(covers))
                .setExtras(extras)
            if (music.durationMs > 0) metadata.setDurationMs(music.durationMs.toLong())
            if (music.source == MusicSource.file) metadata.setStation(null)
            return MediaItem.Builder().setMediaId(mediaId).setMediaMetadata(metadata.build()).build()
        }
    }
}
