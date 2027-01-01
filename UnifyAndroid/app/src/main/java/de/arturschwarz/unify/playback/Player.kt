package de.arturschwarz.unify.playback

import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.media.AudioFocusRequest
import android.media.AudioManager
import androidx.annotation.OptIn
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableFloatStateOf
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import androidx.core.content.ContextCompat
import androidx.media3.common.AudioAttributes
import androidx.media3.common.C
import androidx.media3.common.MediaItem
import androidx.media3.common.MimeTypes
import androidx.media3.common.PlaybackException
import androidx.media3.common.util.UnstableApi
import androidx.media3.exoplayer.DefaultRenderersFactory
import androidx.media3.exoplayer.ExoPlayer
import androidx.media3.exoplayer.audio.AudioSink
import androidx.media3.exoplayer.audio.DefaultAudioSink
import androidx.media3.exoplayer.source.DefaultMediaSourceFactory
import de.arturschwarz.unify.core.AppFiles
import de.arturschwarz.unify.core.DEVICE_NAME
import de.arturschwarz.unify.core.HttpFailure
import de.arturschwarz.unify.core.Music
import de.arturschwarz.unify.core.MusicKind
import de.arturschwarz.unify.core.Prefs
import de.arturschwarz.unify.core.Preferences
import de.arturschwarz.unify.core.SoundCloudIDs
import de.arturschwarz.unify.core.Unify
import de.arturschwarz.unify.core.YouTubeIDs
import de.arturschwarz.unify.library.LocalFiles
import de.arturschwarz.unify.soundcloud.SoundCloud
import de.arturschwarz.unify.youtube.MatchQuery
import de.arturschwarz.unify.youtube.TrackMatcher
import de.arturschwarz.unify.youtube.YouTubeFailure
import de.arturschwarz.unify.youtube.YouTubeMusic
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.delay
import kotlinx.coroutines.isActive
import kotlinx.coroutines.launch
import kotlinx.serialization.Serializable
import java.io.File
import kotlin.math.PI
import kotlin.math.cos
import kotlin.math.max
import kotlin.math.min
import kotlin.math.sin

/**
 * How each kind of track becomes audio. A downloaded song plays from its file. Otherwise Spotify
 * supplies metadata only: its tracks play through their YouTube Music match. SoundCloud streams are
 * plain MP3 or unencrypted HLS.
 */
object PlaybackSource {
    class Prepared(val item: MediaItem, /** The YouTube video that plays, when the audio comes from YouTube Music. */ val videoID: String?)

    class LocalFileFailure(message: String) : Exception(message)

    suspend fun prepare(music: Music): Prepared {
        // An audio file on this phone plays from wherever it is now.
        if (music.isLocalFile) {
            val uri = LocalFiles.uri(music.id) ?: throw LocalFileFailure("The file of “${music.title}” is no longer on this $DEVICE_NAME.")
            return Prepared(MediaItem.fromUri(uri), null)
        }
        // A downloaded song plays from its file, with or without the network.
        Downloads.local(music.id)?.let { (file, videoID) -> return Prepared(MediaItem.fromUri(android.net.Uri.fromFile(file)), videoID) }
        if (music.id.startsWith(YouTubeIDs.TRACK)) return youtube(music.id.removePrefix(YouTubeIDs.TRACK))
        if (music.id.startsWith(SoundCloudIDs.TRACK)) {
            val id = music.id.removePrefix(SoundCloudIDs.TRACK).toLongOrNull() ?: throw YouTubeFailure("This item cannot be played.")
            val stream = SoundCloud.stream(id)
            val item = MediaItem.Builder().setUri(stream.url).apply { if (stream.hls) setMimeType(MimeTypes.APPLICATION_M3U8) }.build()
            return Prepared(item, null)
        }
        if (music.id.startsWith("spotify:track:")) {
            val query = MatchQuery(music.id, music.title, music.subtitle, music.durationMs, music.album)
            val videoID = TrackMatcher.resolve(query) ?: throw YouTubeFailure("No YouTube Music recording matches “${music.title}”.")
            return youtube(videoID)
        }
        throw YouTubeFailure("This item cannot be played.")
    }

    private suspend fun youtube(videoID: String): Prepared {
        // Resolved before the item exists, so an unplayable video fails here with its reason.
        YouTubeMusic.stream(videoID)
        return Prepared(MediaItem.Builder().setUri(YouTubeDataSource.uri(videoID)).setMimeType(MimeTypes.AUDIO_MP4).build(), videoID)
    }
}

/** What was playing when the app last closed: the queue, the song in it and where it stopped. */
@Serializable
data class PlaybackResume(
    val queue: List<Music>,
    val index: Int,
    val position: Double,
    val context: Music? = null,
    /** With shuffle on, where each song of the queue stood before it was shuffled; null when it was not. */
    val shuffleOrder: List<Int>? = null,
    /** How many songs after the current one were added with Add to Queue; null for none. */
    val queued: Int? = null,
) {
    val current: Music? get() = queue.getOrNull(index)

    companion object {
        fun read(file: File): PlaybackResume? = AppFiles.read(serializer(), file)?.takeIf { it.current != null }
    }
}

/** What happens at the end of a track, and of the queue. */
enum class RepeatMode {
    /** The queue plays once and stops after its last track. */
    off,
    /** After the last track the queue starts again from the first. */
    all,
    /** The current track plays again each time it ends. */
    one;

    /** The mode the repeat button turns to next: off, the whole list, one song, off again. */
    val cycled: RepeatMode get() = when (this) {
        off -> all
        all -> one
        one -> off
    }

    /**
     * The place in a queue of [count] tracks that follows [index]: when a track ends by itself
     * ([automatic]), or when Next is chosen. Null when nothing follows. Repeat One holds a track only as
     * it ends; Next still moves on.
     */
    fun following(index: Int, count: Int, automatic: Boolean): Int? {
        if (count <= 0) return null
        if (automatic && this == one) return index
        if (index + 1 < count) return index + 1
        return if (this == all) 0 else null
    }
}

/** A queue's shuffled order: places in the order it had, and the way back to that order. */
object QueueShuffle {
    /** The places 0..<count with [first] at the start, then those in [kept] as they are, and the others after them at random. */
    fun order(count: Int, first: Int, kept: List<Int> = emptyList()): List<Int> {
        if (first !in 0 until count) return (0 until count).shuffled()
        val leading = listOf(first) + kept.filter { it != first && it in 0 until count }
        val taken = leading.toSet()
        return leading + (0 until count).filter { it !in taken }.shuffled()
    }

    /** The items in [order]: the shuffled queue. */
    fun <T> apply(order: List<Int>, items: List<T>): List<T>? = if (isValid(order, items.size)) order.map { items[it] } else null

    /** The items of a queue shuffled in [order], put back in the order they had. */
    fun <T> unshuffle(items: List<T>, order: List<Int>): List<T>? {
        if (!isValid(order, items.size) || items.isEmpty()) return null
        val original = MutableList(items.size) { items[0] }
        order.forEachIndexed { place, from -> original[from] = items[place] }
        return original
    }

    /** The places of [songs] in the order [listed] has them. Songs it no longer has go last. */
    fun arrangement(songs: List<Music>, listed: List<Music>): List<Int> {
        val rank = HashMap<String, Int>()
        listed.forEachIndexed { place, song -> rank.putIfAbsent(song.id, place) }
        return songs.indices.sortedWith { a, b ->
            val first = rank[songs[a].id] ?: Int.MAX_VALUE
            val second = rank[songs[b].id] ?: Int.MAX_VALUE
            if (first == second) a.compareTo(b) else first.compareTo(second)
        }
    }

    /** The songs added with Add to Queue still waiting when playback moves from [index] to [position]. */
    fun queued(queued: Int, index: Int, position: Int): Int = when (position) {
        index -> queued
        index + 1 -> max(queued - 1, 0)
        else -> 0
    }

    /** Whether [order] holds each place of a queue of [count] songs exactly once. */
    fun isValid(order: List<Int>, count: Int): Boolean = order.size == count && order.toSet() == (0 until count).toSet()
}

/**
 * The queue and the engines that play it. An engine is an ExoPlayer for one song at a time; a
 * crossfade hands the current song to another one. The media session (notification, lock screen,
 * Bluetooth and Android Auto) follows this through `SessionPlayer`.
 */
@OptIn(UnstableApi::class)
object Player {
    var queue: List<Music> by mutableStateOf(emptyList())
        private set
    var index: Int? by mutableStateOf(null)
        private set
    var isPlaying: Boolean by mutableStateOf(false)
        private set
    var isLoading: Boolean by mutableStateOf(false)
        private set
    var position: Double by mutableStateOf(0.0)
        private set
    var duration: Double by mutableStateOf(0.0)
        private set
    var message: String? by mutableStateOf(null)
        private set
    /** The YouTube video the current track's audio comes from. */
    var videoID: String? by mutableStateOf(null)
        private set
    /** Whether that video has a music video, asked as the track loads. */
    var hasMusicVideo: Boolean by mutableStateOf(false)
        private set
    /** Video or cover as chosen on the large player for this track; null follows the setting. */
    var videoChoice: Boolean? by mutableStateOf(null)
    /** The playlist the queue was started from, when it was one. */
    var context: Music? by mutableStateOf(null)
        private set
    var repeatMode: RepeatMode by mutableStateOf(RepeatMode.off)
        private set
    /** With shuffle on, where each song of the queue stood before it was shuffled. */
    var shuffleOrder: List<Int>? by mutableStateOf(null)
        private set
    /** How many songs right after the current one were added with Add to Queue and are still to come. */
    var queued: Int by mutableIntStateOf(0)
        private set
    /** Counts the crossfades that gave the current track a new engine, so views that hold on to it take the new one. */
    var engineChanges: Int by mutableIntStateOf(0)
        private set

    val isShuffled: Boolean get() = shuffleOrder != null
    val current: Music? get() = index?.let { queue.getOrNull(it) }
    /** Whether Next leads anywhere: to the next track, or back to the first with Repeat All. */
    val hasNext: Boolean get() = index?.let { repeatMode.following(it, queue.size, false) } != null

    /** Called once for each track heard long enough to count, with the playlist it was played from. */
    var onListened: ((Music, Music?) -> Unit)? = null
    /** Called whenever a track starts: loaded, or handed over by a crossfade. */
    var onTrackStarted: (() -> Unit)? = null
    /** The songs of the list the queue was started from, in the order its page shows them now. */
    var listedOrder: ((Music) -> List<Music>?)? = null
    /** Told whenever what the media session shows changes. */
    val observers = mutableListOf<() -> Unit>()

    val meter = SignalMeter()
    private val volume = 1f
    lateinit var engine: ExoPlayer
        private set

    /** Plays the queue in a Sonos room instead of [engine], while one is chosen. */
    private var sonos: SonosPlayback? = null
    /** The Sonos room chosen, as it was then. */
    private var chosenRoom: SonosRoom? by mutableStateOf(null)
    /** The Sonos room the music plays in, with those grouped with it now; null for this phone. */
    val sonosRoom: SonosRoom? get() = chosenRoom?.let { chosen -> Sonos.rooms.firstOrNull { it.holds(chosen.id) } ?: chosen }
    /** The Sonos room's volume, from 0 to 1. This phone's own is the system's. */
    var sonosVolume: Float by mutableFloatStateOf(0f)
        private set
    /** When Sonos last told the position. */
    private var sonosTold = 0L
    private val awake = SonosAwake()
    /** Whether the current song is loaded, here or in the Sonos room, and not only shown. */
    val isLoaded: Boolean get() = sonos?.loaded ?: (engine.currentMediaItem != null)
    /** Where the song is now, more finely than [position] tells. */
    val positionMs: Long
        get() = when {
            sonos != null -> (position * 1000).toLong() + if (isPlaying) android.os.SystemClock.elapsedRealtime() - sonosTold else 0
            engine.currentMediaItem != null -> engine.currentPosition
            else -> (position * 1000).toLong()
        }

    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.Main.immediate)
    private var started = false
    private var listened = false
    private var standby: Standby? = null
    private var preparing: Job? = null
    private var standbyTried: Pair<Int, Music>? = null
    private var fading: ExoPlayer? = null
    private var fade: Job? = null
    private var resumeAt: Pair<Int, Double>? = null
    private var resumeFile: File? = null
    private var generation = 0
    private var seeking = false
    private var seeks = 0
    private var ticker: Job? = null
    private var loadJob: Job? = null
    private var lastSaved = 0L

    private class Standby(val index: Int, val music: Music, val player: ExoPlayer, val prepared: PlaybackSource.Prepared)

    // Audio focus: this app's engines take it as one.
    private val audio by lazy { Unify.context.getSystemService(AudioManager::class.java) }
    private var focusRequest: AudioFocusRequest? = null
    private var pausedForFocus = false

    /** Sets up the engine and restores what played last. Runs once, on the main thread. */
    fun start(resume: File? = AppFiles.cacheFolder("Playback").let { File(it, "last-played.json") }) {
        if (started) return
        started = true
        Equalizer.load()
        repeatMode = runCatching { RepeatMode.valueOf(Prefs.string("player.repeat") ?: "off") }.getOrDefault(RepeatMode.off)
        engine = makeEngine()
        attach(engine)
        resumeFile = resume
        resume?.let { file -> PlaybackResume.read(file)?.let(::restore) }
        ContextCompat.registerReceiver(Unify.context, object : BroadcastReceiver() {
            override fun onReceive(context: Context, intent: Intent) {
                // Headphones out: the music stops rather than coming out of the speaker.
                if (intent.action == AudioManager.ACTION_AUDIO_BECOMING_NOISY && sonos == null) pause()
            }
        }, IntentFilter(AudioManager.ACTION_AUDIO_BECOMING_NOISY), ContextCompat.RECEIVER_NOT_EXPORTED)
        ticker = scope.launch {
            while (isActive) {
                delay(500)
                tick()
            }
        }
    }

    private fun changed() {
        observers.toList().forEach { it() }
    }

    // Picking up where it stopped

    /** The song playing (or paused) now and where it is, for the next launch; null with nothing queued. */
    val resumeState: PlaybackResume?
        get() {
            val index = index ?: return null
            if (index !in queue.indices) return null
            var seconds = position
            if (engine.currentMediaItem != null) seconds = engine.currentPosition / 1000.0
            else resumeAt?.let { if (it.first == index) seconds = it.second }
            return PlaybackResume(queue, index, max(0.0, seconds), context, shuffleOrder, if (queued > 0) queued else null)
        }

    /** Shows [saved]'s song paused where it stopped, without loading it: Play does that. Whatever played before stops. */
    fun restore(saved: PlaybackResume) {
        val music = saved.current ?: return
        generation++
        seeks++
        seeking = false
        isLoading = false
        message = null
        videoID = null
        hasMusicVideo = false
        videoChoice = null
        listened = false
        endCrossfade()
        dropStandby()
        engine.stop()
        engine.clearMediaItems()
        sonos?.stop()
        awake.set(false)
        queue = saved.queue
        index = saved.index
        context = saved.context
        shuffleOrder = saved.shuffleOrder?.takeIf { QueueShuffle.isValid(it, saved.queue.size) }
        queued = (saved.queued ?: 0).coerceIn(0, max(0, saved.queue.size - saved.index - 1))
        duration = music.durationMs / 1000.0
        position = if (duration > 0) min(saved.position, duration) else saved.position
        resumeAt = saved.index to position
        isPlaying = false
        changed()
    }

    /** Keeps the song and where it stopped, or forgets them when nothing is queued. */
    fun saveResume() {
        val file = resumeFile ?: return
        lastSaved = System.currentTimeMillis()
        val state = resumeState
        if (state != null) AppFiles.write(PlaybackResume.serializer(), state, file) else file.delete()
    }

    /** Follows [player]'s state as that of the current track. */
    private fun attach(player: ExoPlayer) {
        player.addListener(object : androidx.media3.common.Player.Listener {
            override fun onEvents(player: androidx.media3.common.Player, events: androidx.media3.common.Player.Events) {
                if (player !== engine) return
                val playing = player.playWhenReady && player.playbackState != androidx.media3.common.Player.STATE_ENDED &&
                    player.playbackState != androidx.media3.common.Player.STATE_IDLE
                if (playing != isPlaying) {
                    isPlaying = playing
                    changed()
                }
            }

            override fun onPlaybackStateChanged(playbackState: Int) {
                if (player !== engine) return
                if (playbackState == androidx.media3.common.Player.STATE_ENDED) trackEnded()
                changed()
            }

            override fun onPlayerError(error: PlaybackException) {
                if (player !== engine) return
                val reason = (error.cause as? YouTubeDataSource.ResolutionException)?.message ?: error.cause?.message ?: error.message
                message = reason?.let { "This track could not be played: $it" } ?: "This track could not be played."
                isPlaying = false
                changed()
            }
        })
    }

    /** A player for songs. Its sound runs through the equalizer and the signal meter. */
    private fun makeEngine(): ExoPlayer {
        val context = Unify.context
        val renderers = object : DefaultRenderersFactory(context) {
            override fun buildAudioSink(context: Context, enableFloatOutput: Boolean, enableAudioTrackPlaybackParams: Boolean): AudioSink =
                DefaultAudioSink.Builder(context)
                    .setAudioProcessors(arrayOf(EqualizerProcessor(), MeterProcessor(meter)))
                    .build()
        }
        return ExoPlayer.Builder(context, renderers)
            .setMediaSourceFactory(DefaultMediaSourceFactory(MediaSources.factory))
            .setAudioAttributes(AudioAttributes.Builder().setUsage(C.USAGE_MEDIA).setContentType(C.AUDIO_CONTENT_TYPE_MUSIC).build(), false)
            .setHandleAudioBecomingNoisy(false)
            .setWakeMode(C.WAKE_MODE_NETWORK)
            .build()
            .also { it.volume = volume }
    }

    // Controls

    /** Plays [tracks] from [startAt]; [shuffled] plays them in a random order, from a random song, with shuffle on. */
    fun play(tracks: List<Music>, startAt: Int, context: Music? = null, shuffled: Boolean = false) {
        val playable = tracks.filter { it.kind == MusicKind.track }
        if (playable.isEmpty()) return
        val target = tracks.getOrNull(startAt) ?: playable[0]
        this.context = context
        queued = 0
        // A new queue starts its song from the beginning, not where the song restored from the last launch stopped.
        resumeAt = null
        if (shuffled) {
            val order = QueueShuffle.order(playable.size, playable.indices.random())
            queue = QueueShuffle.apply(order, playable) ?: playable
            shuffleOrder = order
            load(0)
        } else {
            queue = playable
            shuffleOrder = null
            load(playable.indexOf(target).takeIf { it >= 0 } ?: 0)
        }
    }

    /** Turns shuffle on or off for the queue playing, keeping the current song and the songs added with Add to Queue next. */
    fun toggleShuffle() {
        val index = index ?: return
        if (index !in queue.indices) return
        val added = (index + 1) until min(index + 1 + queued, queue.size)
        val now: Int
        val order = shuffleOrder
        if (order != null) {
            val original = QueueShuffle.unshuffle(queue, order) ?: return
            val current = order[index]
            val kept = added.map { order[it] }
            val listed = context?.let { listedOrder?.invoke(it) }
            val arranged = (listed?.let { QueueShuffle.arrangement(original, it) } ?: original.indices.toList()).toMutableList()
            arranged.removeAll(kept.toSet())
            val place = arranged.indexOf(current)
            if (place < 0) return
            arranged.addAll(place + 1, kept)
            queue = arranged.map { original[it] }
            shuffleOrder = null
            now = place
        } else {
            if (queue.size <= 1) return
            val newOrder = QueueShuffle.order(queue.size, index, added.toList())
            queue = QueueShuffle.apply(newOrder, queue) ?: queue
            shuffleOrder = newOrder
            now = 0
        }
        // The song plays on; only its place in the queue changes, and with it what comes next.
        resumeAt?.let { if (it.first == index) resumeAt = now to it.second }
        this.index = now
        dropStandby()
        lineUp()
        changed()
    }

    /** Plays [songs] after the current one, after those added before them, and before the rest of the list. */
    fun addToQueue(songs: List<Music>) {
        val tracks = songs.filter { it.kind == MusicKind.track }
        if (tracks.isEmpty()) return
        val index = index
        if (index == null || index !in queue.indices) {
            restore(PlaybackResume(tracks, 0, 0.0))
            return
        }
        val place = min(index + 1 + queued, queue.size)
        shuffleOrder?.let { order ->
            // Shuffled, they stand at the end of the order the list had: turning shuffle off keeps them next all the same.
            shuffleOrder = order.subList(0, place) + (order.size until order.size + tracks.size) + order.subList(place, order.size)
        }
        queue = queue.subList(0, place) + tracks + queue.subList(place, queue.size)
        queued += tracks.size
        dropStandby()
        lineUp()
        changed()
    }

    private fun moveQueued(position: Int) {
        val index = index ?: return
        queued = QueueShuffle.queued(queued, index, position)
    }

    /** Plays the song restored from the last launch, from where it stopped. */
    fun playRestored() {
        val index = index ?: return
        if (isLoaded || isLoading || index !in queue.indices) return
        load(index)
    }

    fun play() {
        sonos?.let { sonos ->
            if (sonos.loaded) {
                showPlaying(true)
                sonos.resume()
            } else if (!isLoading) index?.let(::load)
            return
        }
        if (engine.currentMediaItem == null) {
            index?.let(::load)
            return
        }
        if (engine.playbackState == androidx.media3.common.Player.STATE_ENDED) engine.seekTo(0)
        if (!takeFocus()) return
        engine.play()
    }

    fun pause() {
        sonos?.let { sonos ->
            if (sonos.loaded) sonos.pause()
            else if (isLoading) {
                // Not put on yet: it is not, once it is handed over.
                generation++
                isLoading = false
                index?.let { resumeAt = it to position }
            }
            showPlaying(false)
            saveResume()
            changed()
            return
        }
        if (engine.currentMediaItem == null && isLoading) {
            // Paused before the song could start: it is not started once it is ready.
            generation++
            loadJob?.cancel()
            isLoading = false
            index?.let { resumeAt = it to position }
            changed()
            return
        }
        endCrossfade()
        engine.pause()
        saveResume()
    }

    fun togglePlayPause() {
        if (isLoading) return pause()
        if (sonos != null) return if (isPlaying) pause() else play()
        if (engine.currentMediaItem == null) {
            index?.let(::load)
            return
        }
        if (!engine.playWhenReady || engine.playbackState == androidx.media3.common.Player.STATE_ENDED) play() else pause()
    }

    fun next() {
        val index = index ?: return
        val following = repeatMode.following(index, queue.size, false) ?: return
        load(following)
    }

    fun setRepeat(mode: RepeatMode) {
        repeatMode = mode
        Prefs.setString("player.repeat", mode.name)
        lineUp()
        changed()
    }

    fun cycleRepeat() = setRepeat(repeatMode.cycled)

    /** The track played to its end: the next one starts, the same one again, or playback stops. */
    private fun trackEnded() {
        val index = index ?: return
        val following = repeatMode.following(index, queue.size, true)
        if (following == null) {
            isPlaying = false
            changed()
            return
        }
        if (following == index && sonos == null) {
            // The same item plays again from its start, without loading it anew; it counts as heard again.
            listened = false
            seek(0.0)
            engine.play()
        } else {
            load(following)
        }
    }

    /** Past the first three seconds, back to the start of the song; otherwise the song before. */
    fun previous() {
        val index = index ?: return
        if (position > 3 || index == 0) seek(0.0) else load(index - 1)
    }

    /** The song Next goes to, and the one before the current one: the covers on either side of it. */
    val upcoming: Music? get() = index?.let { repeatMode.following(it, queue.size, false) }?.let(queue::getOrNull)
    val preceding: Music? get() = index?.let { queue.getOrNull(it - 1) }

    /** Plays the song before, also when the current one has played for a while, which Previous starts again. */
    fun playPreceding() {
        val index = index ?: return
        if (index > 0) load(index - 1)
    }

    fun seek(seconds: Double) {
        val index = index
        if (!isLoaded && index != null && (sonos != null || !isLoading)) {
            resumeAt = index to seconds
            position = seconds
            changed()
            return
        }
        sonos?.let {
            told(seconds)
            it.seek(seconds)
            changed()
            return
        }
        endCrossfade()
        seeks++
        seeking = true
        position = seconds
        engine.seekTo((seconds * 1000).toLong())
        changed()
    }

    fun jump(position: Int) {
        if (position in queue.indices) load(position)
    }

    // Loading

    private fun load(position: Int) {
        generation++
        val attempt = generation
        seeks++
        seeking = false
        val startAt = resumeAt?.takeIf { it.first == position }?.second
        resumeAt = null
        moveQueued(position)
        index = position
        this.position = startAt ?: 0.0
        duration = queue[position].durationMs / 1000.0
        message = null
        videoID = null
        hasMusicVideo = false
        videoChoice = null
        listened = false
        isLoading = true
        onTrackStarted?.invoke()
        endCrossfade()
        dropStandby()
        engine.stop()
        engine.clearMediaItems()
        engine.volume = volume
        changed()
        val music = queue[position]
        sonos?.let {
            load(music, position, startAt ?: 0.0, it, attempt)
            return
        }
        // A YouTube Music track's video is the track itself: known before its audio is, so the picture can load alongside.
        if (music.id.startsWith(YouTubeIDs.TRACK)) learn(music.id.removePrefix(YouTubeIDs.TRACK), attempt)
        loadJob?.cancel()
        loadJob = scope.launch {
            try {
                val prepared = PlaybackSource.prepare(music)
                if (attempt != generation) return@launch
                prepared.videoID?.let { if (it != videoID) learn(it, attempt) }
                isLoading = false
                engine.setMediaItem(prepared.item, ((startAt ?: 0.0).takeIf { it >= 1 } ?: 0.0).times(1000).toLong())
                engine.prepare()
                if (takeFocus()) engine.play() else isPlaying = false
                saveResume()
                changed()
            } catch (cancelled: CancellationException) {
                throw cancelled
            } catch (error: Exception) {
                notPlayable(error, position, attempt)
            }
        }
    }

    private suspend fun notPlayable(error: Exception, position: Int, attempt: Int) {
        if (attempt != generation) return
        isLoading = false
        showPlaying(false)
        message = error.message ?: "This track could not be played."
        changed()
        // An unplayable track is skipped. Not when YouTube refuses this connection: the next tracks
        // would be refused too. Nor when it is the Sonos server that fails, which is no fault of the song.
        // Only forward: with Repeat All, a queue that all fails would go round for ever.
        if (position + 1 < queue.size && (error as? YouTubeFailure)?.status != YouTubeFailure.BOT_CHECK && (sonos == null || error !is HttpFailure)) {
            delay(1500)
            if (attempt == generation) next()
        }
    }

    // Sonos

    /** Plays in a Sonos room from now on, or on this phone again (null). The song goes on there from where it is, or stays paused. */
    fun playOn(room: SonosRoom?) {
        if (room?.id == sonosRoom?.id) return
        if (room == null) return moveTo(null)
        val server = Sonos.server ?: return
        moveTo(SonosPlayback(room, server) { SonosAudio.handOver(it, server) })
    }

    fun moveTo(playback: SonosPlayback?) {
        val state = resumeState
        val goesOn = isPlaying || isLoading
        sonos?.leave()
        // The song leaves the engine, or the room before.
        if (state != null) restore(state) else engine.pause()
        awake.set(false)
        sonos = playback
        chosenRoom = playback?.room
        if (playback != null) {
            releaseFocus()
            playback.onState = ::follow
            playback.onTrouble = { trouble ->
                message = trouble
                if (trouble != null) showPlaying(false)
                changed()
            }
            playback.start()
        }
        changed()
        if (goesOn) index?.let(::load)
    }

    /** Sets the Sonos room's volume, from 0 to 1. */
    fun setRoomVolume(volume: Float) {
        val sonos = sonos ?: return
        sonosVolume = volume.coerceIn(0f, 1f)
        sonos.setVolume(sonosVolume)
        changed()
    }

    private fun load(music: Music, position: Int, start: Double, sonos: SonosPlayback, attempt: Int) {
        // Quiet at once, as on this phone: the next song may take a moment to be handed over.
        sonos.hush()
        showPlaying(false)
        awake.set(true)
        loadJob?.cancel()
        // Not cancelled by the next load: a song already put on has to be taken off again.
        scope.launch {
            try {
                val state = sonos.play(music, position, start) { attempt == generation && sonos === this@Player.sonos } ?: return@launch
                // Paused, or another song chosen, just as it was put on.
                if (attempt != generation || sonos !== this@Player.sonos) return@launch sonos.hush()
                isLoading = false
                showPlaying(true)
                follow(state, null)
                // The slider can have been moved while the song was on its way.
                resumeAt?.let { (place, seconds) ->
                    if (place == position) {
                        resumeAt = null
                        seek(seconds)
                    }
                }
                lineUp()
                saveResume()
                changed()
            } catch (cancelled: CancellationException) {
                throw cancelled
            } catch (error: Exception) {
                if (sonos === this@Player.sonos) notPlayable(error, position, attempt)
            }
        }
    }

    /** Hands the Sonos room the songs that follow the current one. */
    private fun lineUp() {
        val sonos = sonos?.takeIf { it.loaded } ?: return
        var place = index ?: return
        val songs = ArrayList<Pair<Int, Music>>()
        while (songs.size < SonosPlayback.AHEAD) {
            place = repeatMode.following(place, queue.size, true) ?: break
            songs.add(place to queue[place])
        }
        sonos.lineUp(songs)
    }

    /** Takes over what the Sonos room does: also when it was paused, or its volume changed, from elsewhere. */
    private fun follow(state: SonosState, volume: Float?) {
        val sonos = sonos ?: return
        if (volume != null && volume != sonosVolume) {
            sonosVolume = volume
            changed()
        }
        if (!sonos.loaded) return
        if (state.session != sonos.session || state.state == null || state.state == "released") {
            // Something else plays there now; Play takes the room back.
            sonos.lost()
            index?.let { resumeAt = it to position }
            showPlaying(false)
            return changed()
        }
        if (state.item != null && state.item != sonos.current?.id) {
            val entry = sonos.advance(state.item)
            // A song lined up before the queue changed has started meanwhile: the right one instead.
            if (entry == null || queue.getOrNull(entry.index) != entry.music) return trackEnded()
            moveQueued(entry.index)
            index = entry.index
            message = null
            listened = false
            videoChoice = null
            position = 0.0
            duration = entry.music.durationMs / 1000.0
            onTrackStarted?.invoke()
            lineUp()
            saveResume()
            changed()
        }
        state.duration?.let { if (it > 0 && it != duration) { duration = it; changed() } }
        state.position?.let {
            // Moved from elsewhere: the media session's own clock for the song would not know.
            val moved = kotlin.math.abs(it - position) > 3
            told(it)
            if (moved) changed()
        }
        when (state.state) {
            "playing" -> {
                showPlaying(true)
                countListening()
            }
            "paused" -> showPlaying(false)
            "ended" -> {
                sonos.lost()
                showPlaying(false)
                trackEnded()
            }
            "failed" -> {
                sonos.lost()
                showPlaying(false)
                message = "The Sonos speaker could not play this song."
                changed()
            }
        }
    }

    private fun told(seconds: Double) {
        position = seconds
        sonosTold = android.os.SystemClock.elapsedRealtime()
    }

    private fun showPlaying(playing: Boolean) {
        awake.set(sonos != null && (playing || isLoading))
        if (isPlaying == playing) return
        isPlaying = playing
        changed()
    }

    private fun learn(id: String, attempt: Int) {
        videoID = id
        scope.launch {
            val found = runCatching { YouTubeMusic.hasMusicVideo(id) }.getOrDefault(false)
            if (attempt == generation) hasMusicVideo = found
        }
    }

    private fun tick() {
        if (engine.currentMediaItem == null) return
        val itemDuration = engine.duration
        if (itemDuration != C.TIME_UNSET && itemDuration > 0) duration = itemDuration / 1000.0
        if (seeking && engine.playbackState == androidx.media3.common.Player.STATE_READY) seeking = false
        if (!seeking) position = engine.currentPosition / 1000.0
        considerCrossfade()
        if (engine.isPlaying) countListening()
        val current = current
        if (engine.isPlaying && System.currentTimeMillis() - lastSaved > 15_000) saveResume()
        // Debug builds report the decoded signal: a moving position does not prove there is sound.
        if (de.arturschwarz.unify.BuildConfig.DEBUG && ++ticks % 6 == 0) {
            val reading = meter.snapshot()
            val (rms, samples) = reading.since(lastLoggedReading)
            lastLoggedReading = reading
            android.util.Log.d("UnifyMeter", "position=${"%.1f".format(position)}/${"%.1f".format(duration)} rms=${"%.4f".format(rms)} samples=$samples " +
                "state=${engine.playbackState} playing=${engine.isPlaying} track=${current?.id}")
        }
    }

    private fun countListening() {
        val current = current
        if (listened || position < listenThreshold(duration) || current == null) return
        listened = true
        onListened?.invoke(current, context)
    }

    private var lastLoggedReading = meter.snapshot()
    private var ticks = 0

    /** How far into a track it counts as heard: ten seconds, or half of a very short one. */
    fun listenThreshold(duration: Double): Double = if (duration > 0) min(10.0, duration / 2) else 10.0

    // Crossfade

    /** How many seconds the end of a song and the start of the next overlap, as set in Settings. */
    val crossfadeSeconds: Double get() = Prefs.double(Preferences.CROSSFADE).coerceIn(0.0, 12.0)

    /** Near the end of a song that another follows: the next one is made ready in time, then faded in as this one fades out. */
    private fun considerCrossfade() {
        val overlap = crossfadeSeconds
        val index = index ?: return
        if (overlap <= 0 || fading != null || seeking || isLoading || !engine.isPlaying) return
        val following = repeatMode.following(index, queue.size, true) ?: return
        if (following == index || duration <= overlap * 2 + 2) return
        val remaining = duration - position
        if (remaining <= overlap + 20 && (standbyTried?.first != following || standbyTried?.second != queue[following])) prepareStandby(following)
        val ready = standby
        if (remaining <= overlap && ready != null && ready.index == following && ready.music == queue[following] &&
            ready.player.playbackState == androidx.media3.common.Player.STATE_READY) {
            startCrossfade(ready, max(remaining, 0.5))
        }
    }

    private fun prepareStandby(position: Int) {
        if (preparing != null) return
        val attempt = generation
        val music = queue[position]
        standbyTried = position to music
        preparing = scope.launch {
            try {
                val prepared = runCatching { PlaybackSource.prepare(music) }.getOrNull() ?: return@launch
                if (attempt != generation || queue.getOrNull(position) != music) return@launch
                releaseStandby()
                val player = makeEngine()
                player.volume = 0f
                // Given the item now, the player reads ahead while the current song plays on.
                player.setMediaItem(prepared.item)
                player.prepare()
                standby = Standby(position, music, player, prepared)
            } finally {
                if (attempt == generation) preparing = null
            }
        }
    }

    private fun dropStandby() {
        preparing?.cancel()
        preparing = null
        standbyTried = null
        releaseStandby()
    }

    private fun releaseStandby() {
        val ready = standby ?: return
        ready.player.release()
        standby = null
    }

    /** The next song becomes the current one at once, in its own engine, crossed over [seconds] with equal-power curves. */
    private fun startCrossfade(next: Standby, seconds: Double) {
        standby = null
        val outgoing = engine
        fading = outgoing
        engine = next.player
        engineChanges++
        attach(engine)
        generation++
        val attempt = generation
        seeks++
        seeking = false
        moveQueued(next.index)
        index = next.index
        position = 0.0
        duration = next.music.durationMs / 1000.0
        message = null
        videoID = null
        hasMusicVideo = false
        videoChoice = null
        listened = false
        isLoading = false
        onTrackStarted?.invoke()
        val id = next.prepared.videoID ?: next.music.id.takeIf { it.startsWith(YouTubeIDs.TRACK) }?.removePrefix(YouTubeIDs.TRACK)
        id?.let { learn(it, attempt) }
        engine.volume = 0f
        engine.play()
        isPlaying = true
        changed()
        val incoming = engine
        fade = scope.launch {
            val steps = max((seconds * 25).toInt(), 1)
            for (step in 1..steps) {
                delay((seconds / steps * 1000).toLong())
                if (fading !== outgoing) return@launch
                val progress = step.toDouble() / steps
                incoming.volume = volume * sin(progress * PI / 2).toFloat()
                outgoing.volume = volume * cos(progress * PI / 2).toFloat()
            }
            endCrossfade()
        }
    }

    /** Stops the song fading out, if one is, and gives the current one its full volume. */
    private fun endCrossfade() {
        fade?.cancel()
        fade = null
        val outgoing = fading ?: return
        outgoing.release()
        fading = null
        engine.volume = volume
    }

    // Audio focus

    private val focusListener = AudioManager.OnAudioFocusChangeListener { change ->
        scope.launch {
            when (change) {
                AudioManager.AUDIOFOCUS_LOSS -> {
                    pausedForFocus = false
                    pause()
                    releaseFocus()
                }
                AudioManager.AUDIOFOCUS_LOSS_TRANSIENT -> if (engine.playWhenReady) {
                    pausedForFocus = true
                    engine.pause()
                }
                AudioManager.AUDIOFOCUS_GAIN -> if (pausedForFocus) {
                    pausedForFocus = false
                    engine.play()
                }
            }
        }
    }

    private fun takeFocus(): Boolean {
        val request = focusRequest ?: AudioFocusRequest.Builder(AudioManager.AUDIOFOCUS_GAIN)
            .setAudioAttributes(android.media.AudioAttributes.Builder().setUsage(android.media.AudioAttributes.USAGE_MEDIA)
                .setContentType(android.media.AudioAttributes.CONTENT_TYPE_MUSIC).build())
            .setOnAudioFocusChangeListener(focusListener)
            .build().also { focusRequest = it }
        return audio.requestAudioFocus(request) != AudioManager.AUDIOFOCUS_REQUEST_FAILED
    }

    private fun releaseFocus() {
        focusRequest?.let { audio.abandonAudioFocusRequest(it) }
    }
}
